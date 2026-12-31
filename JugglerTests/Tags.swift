import Testing

extension Tag {
    /// Tests that hit the HTTP server, a terminal bridge, or other out-of-process resources.
    @Tag static var integration: Self

    // periphery:ignore - reserved for tagging slow tests
    @Tag static var slow: Self

    // periphery:ignore - reserved for investigating flaky tests that need isolating
    @Tag static var flaky: Self

    /// Idle-CPU and leak regression guards. `just test` and `just coverage` run them
    /// with the rest of JugglerTests; `just test-perf` runs only the suite that carries them.
    @Tag static var performance: Self
}
