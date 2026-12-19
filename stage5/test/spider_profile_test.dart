import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/features/progress/data/spider_profile_repository.dart';
import 'package:stage5/features/progress/domain/spider_profile.dart';

void main() {
  SpiderProfile profile({
    String id = '',
    String owner = 'athlete',
    int revision = 0,
    double value = 2.5,
  }) =>
      SpiderProfile(
        id: id,
        ownerId: owner,
        name: 'Climbing',
        revision: revision,
        axes: [
          SpiderAxis(name: 'Strength', value: value),
          const SpiderAxis(name: 'Technique', value: 0),
          const SpiderAxis(name: 'Endurance', value: 4),
        ],
      );

  test('scale uses exact 1/2/5 boundaries and keeps all-zero charts visible',
      () {
    for (final entry in <double, double>{
      0: 5,
      5: 5,
      5.01: 10,
      10: 10,
      10.1: 20,
      20: 20,
      20.01: 50,
      50: 50,
      50.1: 100,
      100: 100,
      100.1: 200,
      200.1: 500,
      500.1: 1000,
      1000: 1000,
      1000.1: 2000,
      5000.1: 10000,
      10000.1: 20000,
    }.entries) {
      expect(spiderScaleMaximum(entry.key), entry.value);
    }
    expect(spiderScaleMaximum(1e100), 1e100);
  });

  test('invalid axes and values are rejected rather than coerced', () {
    for (final value in [-1.0, double.nan, double.infinity, 1e101]) {
      expect(() => profile(value: value).validate(), throwsArgumentError);
      expect(() => spiderScaleMaximum(value), throwsArgumentError);
    }
    expect(
      () => const SpiderAxis(name: ' ', value: 0).validate(),
      throwsArgumentError,
    );
    expect(
      () => SpiderProfile(id: '', ownerId: 'a', name: 'p', axes: []).validate(),
      throwsArgumentError,
    );
  });

  test(
      'create and explicit update persist decimals and zero, reject stale edits',
      () async {
    final db = FakeFirebaseFirestore();
    final repository =
        SpiderProfileRepository(userId: 'athlete', firestore: db);
    await repository.save(profile());
    final saved = (await repository.watchAll().first).single;
    expect(saved.axes.first.value, 2.5);
    expect(saved.axes[1].value, 0);
    expect(saved.revision, 1);
    await repository.save(profile(id: saved.id, revision: 1, value: 21));
    expect((await repository.watchAll().first).single.scaleMaximum, 50);
    await expectLater(
      repository.save(profile(id: saved.id, revision: 1)),
      throwsStateError,
    );
    await expectLater(repository.delete(saved), throwsStateError);
    final updated = (await repository.watchAll().first).single;
    await repository.delete(updated);
    expect(await repository.watchAll().first, isEmpty);
    await expectLater(repository.save(updated), throwsStateError);
  });

  test('ownership is verified before create, update, or delete', () async {
    final db = FakeFirebaseFirestore();
    final repository =
        SpiderProfileRepository(userId: 'athlete', firestore: db);
    await expectLater(
      repository.save(profile(owner: 'other')),
      throwsStateError,
    );
    await expectLater(
      repository.delete(profile(id: 'x', owner: 'other')),
      throwsStateError,
    );
    await db.doc('users/athlete/spiderProfiles/x').set({
      'ownerId': 'other',
      'name': 'Profile',
      'revision': 1,
      'axes': profile().axes.map((axis) => axis.toMap()).toList(),
    });
    await expectLater(
      repository.save(profile(id: 'x', revision: 1)),
      throwsStateError,
    );
    await expectLater(
      repository.delete(profile(id: 'x', revision: 1)),
      throwsStateError,
    );
  });
}
