import os

extension Logger {
    nonisolated static let serve = Logger(subsystem: "dev.beam.terminal", category: "beam-serve")
}
