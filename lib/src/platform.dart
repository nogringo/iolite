import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_noble/dostr_noble.dart';
import 'package:flutter/foundation.dart';

/// Pure Dart is slow in a browser, so the web signs and verifies through
/// @noble/curves.
LocalSignerFactory platformSignerFactory() =>
    kIsWeb ? const WebSignerFactory() : const Bip340SignerFactory();

EventVerifier platformEventVerifier() =>
    kIsWeb ? const WebEventVerifier() : Bip340EventVerifier();
