import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:stage5/features/progress/domain/spider_profile.dart';

class SpiderProfileRepository {
  SpiderProfileRepository({
    required this.userId,
    FirebaseFirestore? firestore,
  }) : _firestore = firestore ?? FirebaseFirestore.instance;

  final String userId;
  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection('users').doc(userId).collection('spiderProfiles');

  void verifyOwnership(String ownerId) {
    if (userId.isEmpty || ownerId != userId) {
      throw StateError('You can only edit your own profiles.');
    }
  }

  Stream<List<SpiderProfile>> watchAll() => _collection.snapshots().map(
        (snapshot) {
          final profiles = snapshot.docs
              .map((doc) => SpiderProfile.fromMap(doc.id, doc.data()))
              .toList();
          profiles.sort((a, b) {
            final order = a.name.toLowerCase().compareTo(b.name.toLowerCase());
            return order == 0 ? a.id.compareTo(b.id) : order;
          });
          return profiles;
        },
      );

  Future<void> save(SpiderProfile profile) async {
    verifyOwnership(profile.ownerId);
    profile.validate();
    final doc =
        profile.id.isEmpty ? _collection.doc() : _collection.doc(profile.id);
    await _firestore.runTransaction((transaction) async {
      final existing = await transaction.get(doc);
      if (existing.exists) {
        final data = existing.data()!;
        verifyOwnership(data['ownerId'] as String);
        if (data['revision'] != profile.revision) {
          throw StateError('This profile changed. Cancel and reopen Edit.');
        }
      } else if (profile.id.isNotEmpty) {
        throw StateError('This profile was deleted. Cancel and refresh.');
      }
      transaction.set(doc, {
        'ownerId': userId,
        'name': profile.name.trim(),
        'axes': profile.axes.map((axis) => axis.toMap()).toList(),
        'revision': profile.revision + 1,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  Future<void> delete(SpiderProfile profile) async {
    verifyOwnership(profile.ownerId);
    await _firestore.runTransaction((transaction) async {
      final doc = _collection.doc(profile.id);
      final snapshot = await transaction.get(doc);
      if (!snapshot.exists) {
        throw StateError('This profile was already deleted.');
      }
      verifyOwnership(snapshot.data()!['ownerId'] as String);
      if (snapshot.data()!['revision'] != profile.revision) {
        throw StateError('This profile changed. Refresh before deleting.');
      }
      transaction.delete(doc);
    });
  }
}
