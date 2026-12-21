import AppKit
import Darwin
import Foundation

private let targetBundleID = "com.nousresearch.hermes-bundled"
private let delayedCleanupSeconds: TimeInterval = 1.5
private let safePath = "/usr/bin:/bin:/usr/sbin:/sbin"

private final class Logger {
  private let lock = NSLock()
  private let formatter: ISO8601DateFormatter

  init() {
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    self.formatter = fmt
  }

  func log(_ message: String) {
    lock.lock()
    defer { lock.unlock() }
    let timestamp = formatter.string(from: Date())
    fputs("[\(timestamp)] \(message)\n", stdout)
    fflush(stdout)
  }
}

private final class HermesQuitWatcher {
  private let logger = Logger()
  private let cleanupQueue = DispatchQueue(label: "com.fpigeon.hermes-quit-watcher.cleanup")
  private var delayedWorkItem: DispatchWorkItem?
  private var observer: NSObjectProtocol?
  private var signalSources: [DispatchSourceSignal] = []

  func start() {
    installSignalHandlers()

    let center = NSWorkspace.shared.notificationCenter
    observer = center.addObserver(
      forName: NSWorkspace.didTerminateApplicationNotification,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      self?.handleDidTerminate(notification)
    }

    logger.log("Watching for termination of \(targetBundleID) (pid=\(ProcessInfo.processInfo.processIdentifier))")
    RunLoop.main.run()
  }

  private func installSignalHandlers() {
    for sig in [SIGTERM, SIGINT] {
      signal(sig, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      source.setEventHandler { [weak self] in
        let name = sig == SIGTERM ? "SIGTERM" : "SIGINT"
        self?.shutdown(reason: "Received \(name)")
      }
      source.resume()
      signalSources.append(source)
    }
  }

  private func shutdown(reason: String) {
    delayedWorkItem?.cancel()
    delayedWorkItem = nil
    if let observer {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      self.observer = nil
    }
    logger.log("\(reason); exiting.")
    exit(0)
  }

  private func isTargetAppRunning() -> Bool {
    NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == targetBundleID }
  }

  private func handleDidTerminate(_ notification: Notification) {
    guard
      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      app.bundleIdentifier == targetBundleID
    else {
      return
    }

    let appName = app.localizedName ?? targetBundleID
    let pid = app.processIdentifier
    logger.log("Detected termination of \(appName) (\(targetBundleID), pid=\(pid))")

    scheduleCleanup(phase: "immediate")

    delayedWorkItem?.cancel()
    let workItem = DispatchWorkItem { [weak self] in
      self?.scheduleCleanup(phase: "delayed")
    }
    delayedWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + delayedCleanupSeconds, execute: workItem)
  }

  private func scheduleCleanup(phase: String) {
    if isTargetAppRunning() {
      logger.log("Skipping \(phase) cleanup: \(targetBundleID) is running again.")
      return
    }

    cleanupQueue.async { [weak self] in
      self?.runCleanup(phase: phase)
    }
  }

  private func runCleanup(phase: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-c", #"source "$HOME/.config/zsh/macos.zsh" && hermes-stop-local"#]

    var env = ProcessInfo.processInfo.environment
    env["PATH"] = safePath
    if env["HOME"] == nil || env["HOME"]?.isEmpty == true {
      env["HOME"] = NSHomeDirectory()
    }
    process.environment = env

    let outputPipe = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = outputPipe
    process.standardError = outputPipe

    do {
      try process.run()
    } catch {
      logger.log("Cleanup (\(phase)) failed to launch zsh: \(error.localizedDescription)")
      return
    }

    let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    let rawOutput = String(data: outputData, encoding: .utf8) ?? ""
    let condensed = rawOutput
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " | ")

    if condensed.isEmpty {
      logger.log("Cleanup (\(phase)) exit=\(process.terminationStatus)")
    } else {
      logger.log("Cleanup (\(phase)) exit=\(process.terminationStatus): \(condensed)")
    }
  }
}

private let watcher = HermesQuitWatcher()
watcher.start()
