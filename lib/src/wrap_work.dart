import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip13/dostr_nip13.dart';

/// The proof of work (NIP-13) of a gift wrap, in bits. Some relays refuse one
/// that has less, and Flotilla takes a stranger who did less for spam.
const kWrapWork = 16;

/// Signs [wrap] with [key], once its id has [work] bits.
Future<Nip01Event> signWithWork(
  Nip01Event wrap,
  NostrSigner key, {
  required int work,
}) async => key.sign(
  Nip13.meetsMinimum(wrap, work)
      ? wrap
      : await Nip13.mineEvent(wrap, work, isolates: 4),
);
