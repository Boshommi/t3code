extension SessionGrant {
  public static let sourceControlWrite = "source-control:write"
  public static let orchestrationOperate = "orchestration:operate"

  /// True while the answer is unknown: the server refuses what is not allowed either way.
  public static func allows(_ session: JSON?, _ scope: String) -> Bool {
    guard let session, session["authenticated"]?.bool != nil else { return true }
    return allows(session, scope: scope)
  }
}
