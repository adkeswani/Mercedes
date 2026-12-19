import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/progress/data/spider_profile_repository.dart';
import 'package:stage5/features/progress/domain/spider_profile.dart';

final spiderProfileRepositoryProvider =
    Provider<SpiderProfileRepository>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) throw StateError('Sign in to view your profiles.');
  return SpiderProfileRepository(userId: user.uid);
});

final spiderProfilesProvider = StreamProvider.autoDispose<List<SpiderProfile>>(
  (ref) => ref.watch(spiderProfileRepositoryProvider).watchAll(),
);
