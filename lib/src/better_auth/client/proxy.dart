import 'dart:async';

import 'package:re_better_auth/src/better_auth/core/plugin_client.dart';
import 'package:re_better_auth/src/better_fetch/create_fetch.dart';
import 'package:re_better_auth/src/better_fetch/types.dart';
import 'package:re_better_auth/src/better_fetch/utils.dart';
import 'package:re_better_auth/src/nanostores/atom.dart';

/// Method for [path]: forced by [knownPathMethods], else `fetchOptions.method`,
/// else POST when [body] has entries, else GET.
String getMethod(
  String path,
  Map<String, String> knownPathMethods, {
  Map<String, Object?>? body,
  ClientFetchOption? fetchOptions,
}) {
  final method = knownPathMethods[path];
  if (method != null) return method;
  final explicit = fetchOptions?.method;
  if (explicit != null) return explicit;
  if (body != null && body.isNotEmpty) return 'POST';
  return 'GET';
}

/// Sends [routePath] like the JS dynamic proxy for `client.a.b(args)`; on
/// success flips matching atom signals 10 ms later unless `disableSignal`.
Future<BetterFetchResponse<T>> callDynamicPath<T>(
  String routePath, {
  required BetterFetch client,
  required Map<String, String> knownPathMethods,
  required Map<String, Atom<Object?>> atoms,
  required List<ClientAtomListener> atomListeners,
  Map<String, Object?>? body,
  Map<String, Object?>? query,
  ClientFetchOption? fetchOptions,
  ClientFetchOption? defaultFetchOptions,
}) {
  final callOptions = defaultFetchOptions == null && fetchOptions == null
      ? ClientFetchOption()
      : (defaultFetchOptions ?? ClientFetchOption()).merge(fetchOptions);
  final originalOnSuccess = callOptions.onSuccess;
  final method = getMethod(
    routePath,
    knownPathMethods,
    body: body,
    fetchOptions: fetchOptions,
  );
  final extraBody = callOptions.body;
  callOptions
    ..body = isPayloadMethod(method)
        ? <String, Object?>{
            ...?body,
            if (extraBody is Map<String, Object?>) ...extraBody,
          }
        : null
    ..query = query ?? callOptions.query
    ..method = method
    ..onSuccess = (context) async {
      await originalOnSuccess?.call(context);
      if ((callOptions.disableSignal ?? false) || atomListeners.isEmpty) return;
      Set<String>? visited;
      for (final match in atomListeners) {
        if (!match.matcher(routePath)) continue;
        final signal = atoms[match.signal];
        if (signal == null) return;
        visited ??= <String>{};
        if (!visited.add(match.signal)) continue;
        final val = signal.get();
        Timer(const Duration(milliseconds: 10), () => signal.set(val != true));
        match.callback?.call(routePath);
      }
    };
  return client<T>(routePath, callOptions);
}
