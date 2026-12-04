/// Returns true only when the server explicitly authorizes real document
/// intake through both independent release controls.
///
/// The legacy runtime feature flag can remain true during a staged lockdown.
/// Missing, null, or non-boolean second approval must always fail closed.
bool canCollectVerificationDocuments(Map<String, dynamic> status) {
  return status['real_document_collection'] == true &&
      status['verification_intake_approved'] == true &&
      status['maintenance_mode'] == false;
}
