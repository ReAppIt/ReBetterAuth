import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_better_auth/re_better_auth.dart';

void main() {
  group('atom', () {
    test('listen waits for changes; subscribe calls immediately', () {
      final atom = Atom<int>(1);
      final listened = <(int, int?)>[];
      final subscribed = <(int, int?)>[];
      atom
        ..listen((value, old) => listened.add((value, old)))
        ..subscribe((value, old) => subscribed.add((value, old)));

      expect(listened, isEmpty);
      expect(subscribed, [(1, null)]);

      atom.set(2);
      expect(listened, [(2, 1)]);
      expect(subscribed, [(1, null), (2, 1)]);
    });

    test('set ignores an equal value', () {
      final atom = Atom<String>('a');
      var calls = 0;
      atom
        ..listen((_, _) => calls++)
        ..set('a');
      expect(calls, 0);
    });

    test('unsubscribe removes the listener and lowers lc', () {
      final atom = Atom<int>(0);
      var calls = 0;
      final unbind = atom.listen((_, _) => calls++);
      expect(atom.lc, 1);
      unbind();
      atom.set(1);
      expect(calls, 0);
      expect(atom.lc, 0);
    });
  });

  group('onMount', () {
    test('mounts on the first listener and unmounts after the delay', () {
      fakeAsync((async) {
        final atom = Atom<int>(0);
        var mounts = 0;
        var unmounts = 0;
        onMount(atom, () {
          mounts++;
          return () => unmounts++;
        });

        final first = atom.listen((_, _) {});
        final second = atom.listen((_, _) {});
        expect(mounts, 1);

        first();
        second();
        async.elapse(storeUnmountDelay - const Duration(milliseconds: 1));
        expect(unmounts, 0);
        async.elapse(const Duration(milliseconds: 1));
        expect(unmounts, 1);

        atom.listen((_, _) {});
        expect(mounts, 2);
      });
    });

    test('a new listener within the delay keeps the atom mounted', () {
      fakeAsync((async) {
        final atom = Atom<int>(0);
        var unmounts = 0;
        onMount(
          atom,
          () =>
              () => unmounts++,
        );

        atom.listen((_, _) {})();
        async.elapse(const Duration(milliseconds: 500));
        final unbind = atom.listen((_, _) {});
        async.elapse(storeUnmountDelay);
        expect(unmounts, 0);

        unbind();
        async.elapse(storeUnmountDelay);
        expect(unmounts, 1);
      });
    });

    test('get() without listeners mounts and schedules an unmount', () {
      fakeAsync((async) {
        final atom = Atom<int>(5);
        var mounts = 0;
        var unmounts = 0;
        onMount(atom, () {
          mounts++;
          return () => unmounts++;
        });

        expect(atom.get(), 5);
        expect(mounts, 1);
        expect(atom.lc, 0);
        async.elapse(storeUnmountDelay);
        expect(unmounts, 1);
      });
    });

    test('.value does not mount', () {
      final atom = Atom<int>(5);
      var mounts = 0;
      onMount(atom, () {
        mounts++;
        return null;
      });
      expect(atom.value, 5);
      expect(mounts, 0);
    });

    test('mount callbacks run in reverse registration order', () {
      final atom = Atom<int>(0);
      final order = <String>[];
      onMount(atom, () {
        order.add('first');
        return null;
      });
      onMount(atom, () {
        order.add('second');
        return null;
      });
      atom.listen((_, _) {});
      expect(order, ['second', 'first']);
    });
  });

  group('onSet', () {
    test('abort keeps the previous value', () {
      final atom = Atom<int>(1);
      var calls = 0;
      atom.listen((_, _) => calls++);
      final remove = onSet<int>(atom, (event) {
        if (event.newValue.isNegative) event.abort();
      });

      atom.set(-1);
      expect(atom.value, 1);
      expect(calls, 0);

      atom.set(2);
      expect(atom.value, 2);

      remove();
      atom.set(-3);
      expect(atom.value, -3);
    });
  });

  group('listener queue', () {
    test('nested updates run after the current notification round', () {
      final a = Atom<int>(0);
      final b = Atom<int>(0);
      final order = <String>[];
      a
        ..listen((value, _) {
          order.add('a1:$value');
          b.set(value);
        })
        ..listen((value, _) => order.add('a2:$value'));
      b.listen((value, _) => order.add('b:$value'));

      a.set(1);
      expect(order, ['a1:1', 'a2:1', 'b:1']);
    });

    test('unsubscribing drops already queued calls of that listener', () {
      final atom = Atom<int>(0);
      final calls = <String>[];
      late void Function() unbindSecond;
      atom.listen((_, _) {
        calls.add('first');
        unbindSecond();
      });
      unbindSecond = atom.listen((_, _) => calls.add('second'));

      atom.set(1);
      expect(calls, ['first']);
    });

    test('runs remaining listeners after one throws and keeps queue clean', () {
      final a = Atom<int>(0);
      final b = Atom<int>(0);
      final log = <String>[];

      a
        ..listen((_, _) => log.add('first'))
        ..listen((_, _) => throw StateError('boom'))
        ..listen((_, _) => log.add('third'));
      b.listen((value, _) => log.add('b:$value'));

      expect(() => a.set(1), throwsStateError);
      expect(log, ['first', 'third']);

      b.set(2);
      expect(log, ['first', 'third', 'b:2']);
    });

    test(
      'unbinding a shared listener from one store keeps the other queued',
      () {
        int runCase(
          void Function(void Function()) runner,
          void Function(
            Atom<int> a,
            Atom<int> b,
            void Function() unbindA,
            void Function() unbindB,
          )
          body,
        ) {
          final a = Atom<int>(0);
          final b = Atom<int>(0);
          var calls = 0;
          void listener(int _, int? _) => calls++;
          final unbindA = a.listen(listener);
          final unbindB = b.listen(listener);
          runner(() => body(a, b, unbindA, unbindB));
          return calls;
        }

        void inListener(void Function() code) {
          final trigger = Atom<int>(0);
          trigger
            ..listen((_, _) => code())
            ..set(1);
        }

        for (final runner in <void Function(void Function())>[
          batch,
          inListener,
        ]) {
          expect(
            runCase(runner, (a, b, unbindA, _) {
              a.set(1);
              unbindA();
              b.set(1);
            }),
            1,
          );
          expect(
            runCase(runner, (a, _, _, unbindB) {
              a.set(1);
              unbindB();
            }),
            1,
          );
          expect(
            runCase(runner, (a, _, unbindA, _) {
              a.set(1);
              unbindA();
            }),
            0,
          );
          expect(
            runCase(runner, (a, b, unbindA, unbindB) {
              a.set(1);
              b.set(1);
              unbindA();
              unbindB();
            }),
            0,
          );
          expect(
            runCase(runner, (a, b, unbindA, _) {
              a.set(1);
              b.set(1);
              unbindA();
            }),
            1,
          );
        }
      },
    );
  });

  group('eq', () {
    test('compares numbers with Object.is semantics by default', () {
      final events = <double>[];
      final store = Atom<double>(double.nan);
      final unbind = store.listen((value, _) => events.add(value));

      store.set(double.nan);
      expect(events, isEmpty);

      store
        ..set(0.0)
        ..set(-0.0);
      expect(events, hasLength(2));
      expect(events[0].isNegative, isFalse);
      expect(events[1].isNegative, isTrue);
      unbind();
    });

    test('uses custom eq to skip equal values', () {
      final events = <({int id})>[];
      const initial = (id: 1);
      final store = Atom<({int id})>(initial)
        ..eq = (oldValue, newValue) => oldValue.id == newValue.id;
      final unbind = store.listen((value, _) => events.add(value));

      store.set((id: 1));
      expect(events, isEmpty);
      expect(store.get(), same(initial));

      store.set((id: 2));
      expect(events, [(id: 2)]);
      unbind();
    });
  });

  group('batch', () {
    test('fires each listener once with the final value', () {
      final a = Atom<int>(0);
      final events = <(int, int?)>[];
      final unbind = a.listen((value, old) => events.add((value, old)));

      batch(() {
        a
          ..set(1)
          ..set(2)
          ..set(3);
      });

      expect(events, [(3, 0)]);
      unbind();
    });

    test('nested batch flushes only at the outermost exit', () {
      final a = Atom<int>(0);
      final log = <int>[];
      final unbind = a.listen((value, _) => log.add(value));

      batch(() {
        a.set(1);
        batch(() {
          a
            ..set(2)
            ..set(3);
        });
        expect(log, isEmpty);
        a.set(4);
      });

      expect(log, [4]);
      unbind();
    });

    test('batch inside a listener does not replay earlier listeners', () {
      final a = Atom<int>(0);
      final other = Atom<int>(0);
      final log = <String>[];
      a
        ..listen((value, _) {
          log.add('first:$value');
          batch(() => other.set(value));
        })
        ..listen((value, _) => log.add('second:$value'));

      a.set(1);
      expect(log, ['first:1', 'second:1']);
    });

    test('exception inside batch still flushes pending listeners', () {
      final a = Atom<int>(0);
      final log = <int>[];
      final unbind = a.listen((value, _) => log.add(value));

      expect(
        () => batch(() {
          a.set(1);
          throw StateError('boom');
        }),
        throwsStateError,
      );
      expect(log, [1]);
      unbind();
    });

    test('dedupes the same listener across atoms in a batch', () {
      final a = Atom<int>(0);
      final b = Atom<int>(0);
      var calls = 0;
      void listener(int _, int? _) => calls++;
      final unbindA = a.listen(listener);
      final unbindB = b.listen(listener);

      batch(() {
        a.set(1);
        b.set(2);
      });

      expect(calls, 1);
      unbindA();
      unbindB();
    });

    test('calls listener again after re-listening to the same store', () {
      final a = Atom<int>(0);
      final values = <int>[];
      void listener(int value, int? _) => values.add(value);
      var unbind = a.listen(listener);

      batch(() {
        a.set(1);
        unbind();
        unbind = a.listen(listener);
        a.set(2);
      });

      expect(values, [2]);
      unbind();
    });

    test('calls listener again for a store changed after its call', () {
      final a = Atom<int>(0);
      final b = Atom<int>(0);
      final values = <int>[];
      void listener(int value, int? _) => values.add(value);
      final unbindA = a.listen(listener);
      final unbindB = b.listen(listener);
      final unbindSetter = a.listen((_, _) => b.set(5));

      batch(() => a.set(1));

      expect(values, [1, 5]);
      unbindA();
      unbindB();
      unbindSetter();
    });

    test('keeps working when a listener throws during flush', () {
      final a = Atom<int>(0);
      final b = Atom<int>(0);
      final log = <String>[];
      a.listen((_, _) => throw StateError('boom'));
      b.listen((value, _) => log.add('b=$value'));

      expect(
        () => batch(() {
          a.set(1);
          b.set(1);
        }),
        throwsStateError,
      );
      expect(log, ['b=1']);

      b.set(2);
      expect(log, ['b=1', 'b=2']);
    });
  });

  group('lifecycle unbind', () {
    test('onMount and onSet unbind is idempotent', () {
      final store = Atom<int>(0);
      final events = <String>[];
      final removeFirst = onMount(store, () {
        events.add('first');
        return null;
      });
      onMount(store, () {
        events.add('second');
        return null;
      });

      removeFirst();
      removeFirst();

      final unbind = store.listen((_, _) {});
      expect(events, ['second']);
      unbind();
    });

    test('resubscribing resets the unmount delay', () {
      fakeAsync((async) {
        final atom = Atom<int>(0);
        var unmounts = 0;
        onMount(
          atom,
          () =>
              () => unmounts++,
        );

        atom.listen((_, _) {})();
        async.elapse(const Duration(milliseconds: 500));
        final unbind = atom.listen((_, _) {});
        async.elapse(const Duration(milliseconds: 400));
        unbind();
        async.elapse(const Duration(milliseconds: 500));
        expect(unmounts, 0);
        async.elapse(const Duration(milliseconds: 500));
        expect(unmounts, 1);
      });
    });
  });
}
