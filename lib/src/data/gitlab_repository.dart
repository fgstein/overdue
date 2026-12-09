import 'package:drift/drift.dart';

import '../core/local_date.dart';
import 'database.dart';

/// Configured GitLab projects (schema v6).
class GitLabRepository {
  GitLabRepository(this.db, {Clock clock = const SystemClock()}) : _clock = clock;

  final AppDatabase db;
  final Clock _clock;
  int get _now => _clock.now().toUtc().millisecondsSinceEpoch;

  SimpleSelectStatement<$GitlabProjectsTable, GitLabProjectRow> _all() =>
      db.select(db.gitlabProjects)..orderBy([(p) => OrderingTerm.asc(p.path.collate(Collate.noCase))]);

  Stream<List<GitLabProjectRow>> watchProjects() => _all().watch();
  Future<List<GitLabProjectRow>> projects() => _all().get();

  Future<GitLabProjectRow?> find(String host, int remoteId) =>
      (db.select(db.gitlabProjects)..where((p) => p.host.equals(host) & p.remoteId.equals(remoteId))).getSingleOrNull();

  Future<int> add({
    required String host,
    required int remoteId,
    required String path,
    required String name,
    required String webUrl,
  }) => db
      .into(db.gitlabProjects)
      .insert(
        GitlabProjectsCompanion.insert(
          host: host,
          remoteId: remoteId,
          path: path,
          name: name,
          webUrl: webUrl,
          createdAt: _now,
        ),
      );

  Future<void> remove(int id) => (db.delete(db.gitlabProjects)..where((p) => p.id.equals(id))).go();

  /// Refreshes the names (the project may have been renamed or moved) and
  /// clears the error.
  Future<void> markSynced(int id, {required String path, required String name, required String webUrl, int? at}) =>
      (db.update(db.gitlabProjects)..where((p) => p.id.equals(id))).write(
        GitlabProjectsCompanion(
          path: Value(path),
          name: Value(name),
          webUrl: Value(webUrl),
          lastSyncAt: Value(at ?? _now),
          lastError: const Value(null),
        ),
      );

  Future<void> markError(int id, String error) => (db.update(
    db.gitlabProjects,
  )..where((p) => p.id.equals(id))).write(GitlabProjectsCompanion(lastError: Value(error)));
}
