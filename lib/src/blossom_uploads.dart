import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';

/// The Blossom servers [pubkey] lists (kind 10063), or [fallback] when it
/// lists none.
Future<List<String>> blossomServersFor(
  BlossomServersFetcher fetcher,
  String pubkey, {
  required List<String> fallback,
}) async {
  final lookup = await fetcher.lookup(pubkey);
  if (lookup is EventFound) {
    final listed = blossomServersOf(lookup.event);
    if (listed.isNotEmpty) return [for (final server in listed) '$server'];
  }
  return fallback;
}

/// Where each server that took the blob of [hash] serves it.
List<String> uploadedUrls(List<BlobUploadResult> results, String hash) => [
  for (final result in results)
    if (result.success) _urlOf(result, hash),
];

/// What each server answered to an upload none of them took, in English.
String uploadRefusals(List<BlobUploadResult> results) => results
    .map((result) {
      final why = result.reason ?? result.error ?? result.statusCode;
      return '${result.serverUrl}: $why';
    })
    .join(', ');

String _urlOf(BlobUploadResult result, String hash) {
  final url = result.descriptor?.url ?? '';
  final uri = Uri.tryParse(url);
  return uri != null && uri.hasScheme && uri.host.isNotEmpty
      ? url
      : '${result.serverUrl}/$hash';
}
