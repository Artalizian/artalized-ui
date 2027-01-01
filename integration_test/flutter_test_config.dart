// Copyright 2026 Dennis Logghe
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:async';
import 'dart:io';

/// Set by run_integration_tests.sh unless the server under test uses the default port.
const _blockDefaultServer = bool.fromEnvironment('ARTALIZED_TEST_BLOCK_DEFAULT_SERVER');

const _defaultServerPort = 8765;

/// Keeps the app under test away from a server that happens to run on the default port, such as
/// the developer's own. Most tests give the app a fake sign-in and fakes for the services they use;
/// any other service of the app calls the default address, where a real server refuses that sign-in
/// and the app signs out in the middle of the test.
final class _WithoutDefaultServer extends IOOverrides {
  static bool _isBlocked(dynamic host, int port) {
    final address = host is InternetAddress ? host.address : '$host';
    return port == _defaultServerPort &&
        const ['localhost', '127.0.0.1', '::1'].contains(address);
  }

  static SocketException _refusal(int port) => SocketException(
        'The integration tests do not use the server on the default port',
        port: port,
      );

  @override
  Future<Socket> socketConnect(
    dynamic host,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
    Duration? timeout,
  }) {
    if (_isBlocked(host, port)) {
      return Future.error(_refusal(port));
    }
    return super.socketConnect(
      host,
      port,
      sourceAddress: sourceAddress,
      sourcePort: sourcePort,
      timeout: timeout,
    );
  }

  @override
  Future<ConnectionTask<Socket>> socketStartConnect(
    dynamic host,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
  }) {
    if (_isBlocked(host, port)) {
      return Future.error(_refusal(port));
    }
    return super.socketStartConnect(
      host,
      port,
      sourceAddress: sourceAddress,
      sourcePort: sourcePort,
    );
  }
}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  if (_blockDefaultServer) {
    IOOverrides.global = _WithoutDefaultServer();
  }
  await testMain();
}
