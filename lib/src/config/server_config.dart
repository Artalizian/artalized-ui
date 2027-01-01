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

import 'package:flutter/foundation.dart';

import '../endpoints/endpoint_list_controller.dart';

class ServerConfig extends ChangeNotifier {
  ServerConfig({required String initialUrl}) : _url = _normalize(initialUrl);

  String _url;
  EndpointListController? _followed;

  String get url => _url;
  Uri get uri => Uri.parse(_url);

  /// Makes [url] always equal the active saved endpoint's URL. Once following,
  /// [setUrl] edits the active endpoint instead of a private copy, so the
  /// saved list stays the single source of the server address.
  void follow(EndpointListController controller) {
    _followed?.removeListener(_syncFromFollowed);
    _followed = controller;
    controller.addListener(_syncFromFollowed);
    _syncFromFollowed();
  }

  void _syncFromFollowed() {
    final active = _followed?.active;
    if (active != null) {
      _setLocal(active.url);
    }
  }

  /// Resolves to why the address was refused, or null when it is in use.
  /// [insecureAcknowledged] says that the user accepted plain http to a remote
  /// host for this address; left out, the answer given for the address in use
  /// counts.
  Future<String?> setUrl(String newUrl, {bool? insecureAcknowledged}) async {
    final followed = _followed;
    final active = followed?.active;
    if (followed == null || active == null) {
      _setLocal(newUrl);
      return null;
    }
    final result = await followed.updateUrl(
      active.id,
      newUrl,
      insecureAcknowledged: insecureAcknowledged ?? active.insecureAcknowledged,
    );
    return result.isOk ? null : result.message;
  }

  @override
  void dispose() {
    _followed?.removeListener(_syncFromFollowed);
    super.dispose();
  }

  void _setLocal(String newUrl) {
    final normalized = _normalize(newUrl);
    if (normalized == _url) {
      return;
    }
    _url = normalized;
    notifyListeners();
  }

  static String _normalize(String raw) {
    final trimmed = raw.trim();
    if (trimmed.endsWith('/') && trimmed.length > 1) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }
}
