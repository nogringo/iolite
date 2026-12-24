import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// The servers of the pictures of a test, which never answer.
class SilentPictures implements HttpClient {
  final asked = <String>[];

  SilentPictures() {
    debugNetworkImageHttpClientProvider = () => this;
    addTearDown(stop);
  }

  /// To call before the test ends, which checks that nothing was left.
  void stop() => debugNetworkImageHttpClientProvider = null;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    asked.add('$url');
    return Completer<HttpClientRequest>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
