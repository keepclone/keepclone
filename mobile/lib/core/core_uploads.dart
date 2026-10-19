import 'core_bindings.dart';
import 'core_client.dart';

/// The two commands a shell that carries picture uploads sends
/// (`UploadMover.shell`): its start report, and each order's answer.
///
/// **Nothing here reads an answer.** What a status, a body or no answer
/// means — success, a mark, a retry — is the core's alone (ADR-0014
/// §7); these pass the platform's words through unchanged.
extension CoreUploads on CoreClient {
  /// The report: every order the platform still holds, each with its
  /// answer if one came and was not taken. Sent once per opening of the
  /// account, before any [uploadAnswered]; until it is answered the
  /// core hands out no order and writes nothing an answer says.
  ///
  /// Answers once the core has kept what is held, taken the answers in
  /// it and raised what that hands out or cancels. Throws `CoreRefused`
  /// while no account is open or for a fault in this device's storage;
  /// the next opening sends it again.
  Future<void> uploadsHeld(List<HeldUpload> held) =>
      doing(Command.uploadsHeld(held: held));

  /// One order's answer, as the platform read it. Answers once what it
  /// means is written, and also when it writes nothing (an order
  /// cancelled or not out); then the platform may forget it.
  ///
  /// Throws `CoreRefused` while no account is open or for a fault in
  /// this device's storage; then the platform keeps it for the next
  /// report.
  Future<void> uploadAnswered(String address, UploadAnswer answer) =>
      doing(Command.uploadAnswered(address: address, answer: answer));
}
