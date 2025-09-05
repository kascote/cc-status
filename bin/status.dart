#!/usr/bin/env dart

import 'dart:io';

import 'package:cc_status/status.dart';

void main(List<String> arguments) async {
  final statusGenerator = StatusGenerator();
  final result = await statusGenerator.generateStatusLine(arguments);
  stdout.write(result);
}
