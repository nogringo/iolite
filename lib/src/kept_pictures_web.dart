import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

/// A browser keeps the pictures by itself.
class KeptPictures {
  static Future<KeptPictures?> open(http.Client client) async => null;

  ImageProvider at(String url) => NetworkImage(url);

  Future<void> sweep(Set<String> urls) async {}

  Future<void> clear() async {}
}
