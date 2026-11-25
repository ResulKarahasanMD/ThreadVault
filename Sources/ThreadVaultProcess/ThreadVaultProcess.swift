/// ThreadVaultProcess — CLI subprocess supervision (Phase 6).
///
/// Public surface: `ProcessSupervisor`, `ExecutableResolver`, `ProcessRequest` / `ProcessEvent`.
/// Launch is always an absolute binary path + argv array — never `sh -c`.
public enum ThreadVaultProcess {
    public static let moduleReady = true
}
