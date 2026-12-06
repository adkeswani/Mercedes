import 'dart:html' as html;

import 'package:stage5/features/workouts/data/workout_draft_local_store_contract.dart';
import 'package:stage5/features/workouts/data/workout_draft_local_store_map.dart';

WorkoutDraftLocalStore createWorkoutDraftLocalStore() {
  return MapWorkoutDraftLocalStore(html.window.localStorage);
}
