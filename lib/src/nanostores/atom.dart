import 'dart:async';

/// Receives an atom's new value and the value it replaced (`null` on subscribe).
typedef AtomListener<T> = void Function(T value, T? oldValue);

/// Runs when the first listener arrives; may return a cleanup for unmount.
typedef MountInitializer = void Function()? Function();

/// Delay between the last listener leaving and the mount cleanup running.
const Duration storeUnmountDelay = Duration(milliseconds: 1000);

bool _defaultEq<T>(T a, T b) {
  if (a is double && b is double) {
    if (a.isNaN && b.isNaN) return true;
    if (a == 0.0 && b == 0.0) return a.isNegative == b.isNegative;
  }
  return a == b;
}

final class _QueuedCall {
  _QueuedCall(this.listener, this.atom, this.run);

  final Object listener;
  final Atom<Object?> atom;
  final void Function() run;
}

// Shared across atoms so nested updates notify in FIFO order.
final List<_QueuedCall> _listenerQueue = <_QueuedCall>[];
int _lqIndex = 0;
Map<Object, Set<Atom<Object?>>>? _batchSeen;

// Advance _lqIndex before running a listener so nested batch() drains resume.
void _drainQueue() {
  Object? thrown;
  StackTrace? thrownStack;
  while (_lqIndex < _listenerQueue.length) {
    final entry = _listenerQueue[_lqIndex];
    _lqIndex++;
    final pendingStores = _batchSeen?[entry.listener];
    if (pendingStores != null) {
      if (!pendingStores.contains(entry.atom)) continue;
      pendingStores.clear();
    }
    try {
      entry.run();
    } on Object catch (error, stackTrace) {
      thrown = error;
      thrownStack = stackTrace;
    }
  }
  _listenerQueue.clear();
  _lqIndex = 0;
  if (thrown != null) Error.throwWithStackTrace(thrown, thrownStack!);
}

/// Defers notifications until [fn] returns, firing each listener once with the
/// final store values.
void batch(void Function() fn) {
  final outer = _batchSeen == null;
  if (outer) _batchSeen = Map<Object, Set<Atom<Object?>>>.identity();
  try {
    fn();
  } finally {
    if (outer) {
      try {
        if (_listenerQueue.isNotEmpty) _drainQueue();
      } finally {
        _batchSeen = null;
      }
    }
  }
}

/// Port of nanostores `atom` with `batch`, `eq`, `onMount` and `onSet`.
class Atom<T> {
  /// Creates an atom holding [initialValue].
  Atom(T initialValue) : init = initialValue, _value = initialValue;

  /// The value the atom was created with.
  final T init;

  /// Equality check used by [set]; defaults to JS `Object.is` semantics.
  bool Function(T oldValue, T newValue) eq = _defaultEq<T>;

  T _value;
  final List<AtomListener<T>> _listeners = <AtomListener<T>>[];
  final List<MountInitializer> _mountListeners = <MountInitializer>[];
  final List<void Function()> _unmountCallbacks = <void Function()>[];
  final List<void Function(AtomSetEvent<T> event)> _setListeners =
      <void Function(AtomSetEvent<T> event)>[];
  Timer? _unmountTimer;
  bool _active = false;

  /// The current value, read without mounting the atom.
  T get value => _value;

  /// Number of active listeners.
  int get lc => _listeners.length;

  /// Returns the value; with no listeners it mounts and schedules an unmount.
  T get() {
    if (lc == 0) {
      listen((_, _) {})();
    }
    return _value;
  }

  /// Stores [newValue] and notifies listeners when [eq] reports a change.
  void set(T newValue) {
    if (_setListeners.isNotEmpty) {
      var aborted = false;
      final event = AtomSetEvent<T>._(newValue, () => aborted = true);
      if (_setListeners.length == 1) {
        _setListeners[0](event);
      } else {
        for (final listener in _setListeners.reversed.toList()) {
          listener(event);
        }
      }
      if (aborted) return;
    }
    final oldValue = _value;
    if (!eq(oldValue, newValue)) {
      _value = newValue;
      notify(oldValue);
    }
  }

  /// Adds [listener] without calling it; returns the unsubscribe function.
  void Function() listen(AtomListener<T> listener) {
    _unmountTimer?.cancel();
    _unmountTimer = null;
    if (lc == 0 && !_active && _mountListeners.isNotEmpty) {
      _active = true;
      for (final initialize in _mountListeners.reversed.toList()) {
        final destroy = initialize();
        if (destroy != null) _unmountCallbacks.add(destroy);
      }
    }
    _listeners.add(listener);
    return () {
      _batchSeen?[listener]?.remove(this);
      for (var i = _lqIndex; i < _listenerQueue.length;) {
        final entry = _listenerQueue[i];
        if (identical(entry.listener, listener) &&
            identical(entry.atom, this)) {
          _listenerQueue.removeAt(i);
        } else {
          i++;
        }
      }
      final index = _listeners.indexWhere((l) => identical(l, listener));
      if (index != -1) {
        _listeners.removeAt(index);
        if (lc == 0) _off();
      }
    };
  }

  /// Like [listen], but calls [listener] immediately with the current value.
  void Function() subscribe(AtomListener<T> listener) {
    final unbind = listen(listener);
    listener(_value, null);
    return unbind;
  }

  /// Queues every listener with the current value and [oldValue].
  void notify([T? oldValue]) {
    final batchSeen = _batchSeen;
    final runListenerQueue = _listenerQueue.isEmpty && batchSeen == null;
    for (final listener in _listeners) {
      if (batchSeen != null) {
        final pendingStores = batchSeen[listener] ??=
            Set<Atom<Object?>>.identity();
        if (!pendingStores.add(this)) continue;
      }
      _listenerQueue.add(
        _QueuedCall(listener, this, () => listener(_value, oldValue)),
      );
    }
    if (runListenerQueue && _listenerQueue.isNotEmpty) _drainQueue();
  }

  void _off() {
    if (_mountListeners.isEmpty) return;
    _unmountTimer?.cancel();
    _unmountTimer = Timer(storeUnmountDelay, () {
      _unmountTimer = null;
      if (_active && lc == 0) {
        _active = false;
        final callbacks = List<void Function()>.of(_unmountCallbacks);
        _unmountCallbacks.clear();
        for (final destroy in callbacks) {
          destroy();
        }
      }
    });
  }
}

/// A pending [Atom.set]; calling [abort] keeps the old value.
final class AtomSetEvent<T> {
  AtomSetEvent._(this.newValue, this.abort);

  /// The value about to be stored.
  final T newValue;

  /// Cancels the write.
  final void Function() abort;
}

/// Runs [initialize] when [atom] gains its first listener; returns a remover.
void Function() onMount<T>(Atom<T> atom, MountInitializer initialize) {
  atom._mountListeners.add(initialize);
  return () => atom._mountListeners.remove(initialize);
}

/// Calls [listener] before every [Atom.set]; returns a remover.
void Function() onSet<T>(
  Atom<T> atom,
  void Function(AtomSetEvent<T> event) listener,
) {
  atom._setListeners.add(listener);
  return () => atom._setListeners.remove(listener);
}
