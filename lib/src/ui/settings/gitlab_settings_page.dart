import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/app_services.dart';
import '../../core/local_date.dart';
import '../../data/database.dart';
import '../../sync/certificates.dart';
import '../../sync/gitlab/project_url.dart';
import '../../sync/sync_service.dart';
import '../formatting.dart';
import '../widgets/sync_indicator.dart';

/// Settings → GitLab: projects, access token, certificate authority, note
/// identifier and synchronisation interval.
class GitLabSettingsPage extends StatefulWidget {
  const GitLabSettingsPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const GitLabSettingsPage()));

  @override
  State<GitLabSettingsPage> createState() => _GitLabSettingsPageState();
}

class _GitLabSettingsPageState extends State<GitLabSettingsPage> {
  late final SyncService sync = AppScope.of(context).sync!;
  String? _maskedToken;
  List<CertificateInfo> _certs = const [];
  final _noteUser = TextEditingController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _noteUser.text = AppScope.of(context).settings.gitlabNoteUserSetting ?? '';
    unawaited(_reload());
  }

  @override
  void dispose() {
    _noteUser.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final masked = await sync.maskedToken();
    final certs = await sync.importedCertificates();
    if (mounted) {
      setState(() {
        _maskedToken = masked;
        _certs = certs;
      });
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _addProject() async {
    final added = await showDialog<bool>(
      context: context,
      builder: (_) => AddProjectDialog(sync: sync),
    );
    if (added == true) {
      await _reload();
      if (!sync.tokenPersistent) {
        _snack('No system keychain available: the token is kept until Overdue closes and will be asked again.');
      }
    }
  }

  Future<void> _removeProject(GitLabProjectRow p) async {
    final last = sync.projects.length == 1;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Stop synchronising ${p.path}?'),
        content: Text(
          last
              ? 'This is the last project: GitLab synchronisation will be switched off and Overdue will be fully '
                    'offline again. The token stays in the system keychain until you remove it.'
              : 'Its issues will no longer be synchronised.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) await sync.removeProject(p.id);
  }

  Future<void> _replaceToken() async {
    final host = sync.host!;
    final token = await showDialog<String>(
      context: context,
      builder: (_) => TokenDialog(hostKey: host),
    );
    if (token == null) return;
    try {
      final persistent = await sync.replaceToken(token);
      _snack(persistent ? 'Token saved in the system keychain' : 'Token kept in memory until Overdue closes');
    } on SetupException catch (e) {
      _snack(e.message);
    }
    await _reload();
  }

  Future<void> _deleteToken() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Remove the access token?'),
        content: const Text('It is deleted from the system keychain and synchronisation stops until you add one.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    await sync.deleteToken();
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final st = s.settings;
    final today = s.today.value;
    return Scaffold(
      appBar: AppBar(title: const Text('GitLab'), actions: const [SyncIndicator(), SizedBox(width: 4)]),
      body: ListenableBuilder(
        listenable: Listenable.merge([sync, st]),
        builder: (context, _) {
          final projects = sync.projects;
          final host = sync.host;
          final scheme = Theme.of(context).colorScheme;
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                padding: const EdgeInsets.only(bottom: 48),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Text(
                      projects.isEmpty
                          ? 'Synchronise topics with the issues of your GitLab projects. Synchronisation starts as soon '
                                'as you add a project; until then Overdue makes no network request at all.'
                          : 'Issues of these projects are synchronised as topics. Overdue connects to $host only.',
                    ),
                  ),
                  const _Header('Projects'),
                  RadioGroup<int>(
                    groupValue: st.gitlabDefaultProject,
                    onChanged: (v) => st.gitlabDefaultProject = v,
                    child: Column(
                      children: [
                        for (final p in projects)
                          ListTile(
                            leading: projects.length > 1
                                ? Radio<int>(value: p.id)
                                : const Icon(Icons.folder_copy_outlined),
                            title: Text(p.path),
                            subtitle: Text(
                              p.lastError ??
                                  [
                                    if (p.id == st.gitlabDefaultProject && projects.length > 1)
                                      'Default for new topics',
                                    p.lastSyncAt == null
                                        ? 'Not synchronised yet'
                                        : 'Synchronised ${Fmt.timestamp(DateTime.fromMillisecondsSinceEpoch(p.lastSyncAt!), today)}',
                                  ].join(' · '),
                              style: p.lastError == null ? null : TextStyle(color: scheme.error),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Open in GitLab',
                                  icon: const Icon(Icons.open_in_new),
                                  onPressed: () => launchUrl(Uri.parse(p.webUrl)),
                                ),
                                IconButton(
                                  tooltip: 'Stop synchronising',
                                  icon: const Icon(Icons.remove_circle_outline),
                                  onPressed: () => _removeProject(p),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.add_link),
                    title: const Text('Add a project'),
                    subtitle: const Text(
                      'Paste the address of the project, e.g. https://gitlab.example.com/group/project',
                    ),
                    onTap: _addProject,
                  ),
                  if (host != null) ...[
                    const _Header('Access token'),
                    ListTile(
                      leading: const Icon(Icons.key_outlined),
                      title: Text(_maskedToken ?? 'No token for $host'),
                      subtitle: Text(
                        _maskedToken == null
                            ? 'Synchronisation is paused until a token is added.'
                            : _tokenDetails(st.gitlabTokenExpires, st.gitlabTokenCanWrite, sync.tokenPersistent, today),
                      ),
                      trailing: Wrap(
                        spacing: 4,
                        children: [
                          TextButton(onPressed: _replaceToken, child: Text(_maskedToken == null ? 'Add' : 'Replace')),
                          if (_maskedToken != null) TextButton(onPressed: _deleteToken, child: const Text('Remove')),
                        ],
                      ),
                    ),
                    const _Header('Certificate authority'),
                    if (_certs.isEmpty)
                      const ListTile(
                        leading: Icon(Icons.verified_user_outlined),
                        title: Text('System authorities'),
                        subtitle: Text(
                          'Import the certificate of your organisation’s authority if the server uses an internal one.',
                        ),
                      )
                    else
                      for (final c in _certs)
                        ListTile(
                          leading: const Icon(Icons.verified_user),
                          title: Text(c.subject),
                          subtitle: Text(
                            'Valid until ${Fmt.date(LocalDate.fromDateTime(c.notAfter), today)}\nSHA-256 ${c.sha256Fingerprint}',
                          ),
                          isThreeLine: true,
                        ),
                    OverflowBar(
                      alignment: MainAxisAlignment.end,
                      children: [
                        if (_certs.isNotEmpty)
                          TextButton(
                            onPressed: () async {
                              await sync.removeCertificates(host);
                              await _reload();
                            },
                            child: const Text('Remove'),
                          ),
                        TextButton.icon(
                          icon: const Icon(Icons.upload_file),
                          onPressed: () async {
                            if (await importCertificate(context, sync, host)) await _reload();
                          },
                          label: Text(_certs.isEmpty ? 'Import an authority certificate…' : 'Replace…'),
                        ),
                        const SizedBox(width: 8),
                      ],
                    ),
                    const _Header('Action notes'),
                    ListTile(
                      leading: const Icon(Icons.alternate_email),
                      title: const Text('Identifier in notes'),
                      subtitle: Text('Written in issues as “Action @${st.gitlabNoteUser ?? 'userid'} : …”'),
                      trailing: SizedBox(
                        width: 200,
                        child: TextField(
                          controller: _noteUser,
                          decoration: InputDecoration(
                            prefixText: '@',
                            hintText: st.gitlabUsername ?? 'userid',
                            isDense: true,
                          ),
                          onChanged: (v) => st.gitlabNoteUserSetting = v,
                        ),
                      ),
                    ),
                    const _Header('Synchronisation'),
                    ListTile(
                      leading: const Icon(Icons.timer_outlined),
                      title: const Text('Synchronise every'),
                      trailing: DropdownButton<int>(
                        value: st.gitlabSyncMinutes,
                        items: const [
                          DropdownMenuItem(value: 1, child: Text('minute')),
                          DropdownMenuItem(value: 5, child: Text('5 minutes')),
                          DropdownMenuItem(value: 15, child: Text('15 minutes')),
                          DropdownMenuItem(value: 30, child: Text('30 minutes')),
                          DropdownMenuItem(value: 60, child: Text('hour')),
                        ],
                        onChanged: (v) => st.gitlabSyncMinutes = v!,
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.sync),
                      title: Text(syncSummary(sync.status, today)),
                      subtitle: sync.status.message == null
                          ? null
                          : Text(sync.status.message!, style: TextStyle(color: scheme.error)),
                      trailing: FilledButton(
                        onPressed: sync.running ? null : () => sync.syncNow(),
                        child: const Text('Synchronise now'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  static String _tokenDetails(String? expires, bool? canWrite, bool persistent, LocalDate today) {
    final parts = <String>[
      expires == null ? 'No expiry date known' : 'Expires ${Fmt.date(LocalDate.parse(expires), today)}',
      if (canWrite == false) 'missing the “api” scope',
      persistent
          ? 'stored in the system keychain, never in the database or backups'
          : 'no system keychain available: kept in memory until Overdue closes',
    ];
    return parts.join(' · ');
  }
}

/// Picks a PEM/DER file, shows its details and, once confirmed, trusts it
/// for [hostKey]. Returns whether a certificate was imported.
Future<bool> importCertificate(BuildContext context, SyncService sync, String hostKey) async {
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'Certificates', extensions: ['pem', 'crt', 'cer', 'der']),
      XTypeGroup(label: 'All files'),
    ],
    confirmButtonText: 'Import',
  );
  if (file == null || !context.mounted) return false;
  List<CertificateInfo> certs;
  try {
    certs = CertificateInfo.parseFile(await file.readAsBytes());
    checkUsableAsTrustAnchors(certs);
  } on FormatException catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  } on FileSystemException catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Cannot read ${file.name}: ${e.message}')));
    }
    return false;
  }
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => CertificateConfirmDialog(hostKey: hostKey, certs: certs),
  );
  if (ok != true) return false;
  await sync.importCertificates(hostKey, certs);
  return true;
}

class CertificateConfirmDialog extends StatelessWidget {
  const CertificateConfirmDialog({super.key, required this.hostKey, required this.certs});
  final String hostKey;
  final List<CertificateInfo> certs;

  @override
  Widget build(BuildContext context) {
    final today = AppScope.of(context).today.value;
    final leafOnly = certs.every((c) => !c.isAuthority && !c.selfSigned);
    return AlertDialog(
      title: Text('Trust this certificate for $hostKey?'),
      content: SizedBox(
        width: 520,
        child: ListView(
          shrinkWrap: true,
          children: [
            const Text(
              'Check the fingerprint with your IT department before trusting it. It is only used for connections to '
              'this GitLab server.',
            ),
            for (final c in certs) ...[
              const Divider(height: 24),
              _kv('Subject', c.subject),
              _kv('Issued by', c.issuer),
              _kv(
                'Valid',
                '${Fmt.date(LocalDate.fromDateTime(c.notBefore), today)} → '
                    '${Fmt.date(LocalDate.fromDateTime(c.notAfter), today)}',
              ),
              _kv(
                'Type',
                c.isAuthority ? 'Certificate authority' : (c.selfSigned ? 'Self-signed' : 'Server certificate'),
              ),
              _kv('SHA-256', c.sha256Fingerprint),
            ],
            if (leafOnly) ...[
              const SizedBox(height: 12),
              Text(
                'This is a server certificate signed by another authority: import that authority’s certificate '
                'instead, otherwise the connection will still be refused.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Trust')),
      ],
    );
  }

  static Widget _kv(String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 100,
          child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
        Expanded(child: SelectableText(v)),
      ],
    ),
  );
}

/// Link to GitLab's token page with the name and scope pre-filled.
Uri tokenCreationUrl(String hostKey) =>
    Uri.parse('https://$hostKey/-/user_settings/personal_access_tokens?name=Overdue&scopes=api');

class _TokenHelp extends StatelessWidget {
  const _TokenHelp({required this.hostKey});
  final String hostKey;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      icon: const Icon(Icons.open_in_new, size: 16),
      label: const Text('Create a personal access token (scope “api”, with an expiry date)'),
      onPressed: () => launchUrl(tokenCreationUrl(hostKey)),
    ),
  );
}

/// Asks for a token (replacement). Returns it, or null when cancelled.
class TokenDialog extends StatefulWidget {
  const TokenDialog({super.key, required this.hostKey});
  final String hostKey;

  @override
  State<TokenDialog> createState() => _TokenDialogState();
}

class _TokenDialogState extends State<TokenDialog> {
  final _token = TextEditingController();

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Access token for ${widget.hostKey}'),
    content: SizedBox(
      width: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _token,
            obscureText: true,
            autofocus: true,
            enableSuggestions: false,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Personal access token', hintText: 'glpat-…'),
            onSubmitted: (v) => Navigator.pop(context, v),
          ),
          _TokenHelp(hostKey: widget.hostKey),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, _token.text), child: const Text('Check and save')),
    ],
  );
}

/// Project address (+ token the first time). Verifies everything before
/// adding; offers to import the authority certificate on a TLS error.
class AddProjectDialog extends StatefulWidget {
  const AddProjectDialog({super.key, required this.sync});
  final SyncService sync;

  @override
  State<AddProjectDialog> createState() => _AddProjectDialogState();
}

class _AddProjectDialogState extends State<AddProjectDialog> {
  final _url = TextEditingController();
  final _token = TextEditingController();
  late bool _askToken = widget.sync.host == null;
  bool _busy = false;
  String? _error;
  bool _certificateError = false;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  String? get _hostKey {
    try {
      return GitLabProjectUrl.parse(_url.text).hostKey;
    } on FormatException {
      return null;
    }
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
      _certificateError = false;
    });
    try {
      await widget.sync.addProject(_url.text, token: _askToken ? _token.text : null);
      if (mounted) Navigator.pop(context, true);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    } on SetupException catch (e) {
      setState(() {
        _error = e.message;
        _certificateError = e.certificate;
        if (e.needsToken) _askToken = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = _hostKey;
    return AlertDialog(
      title: const Text('Synchronise a GitLab project'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const ValueKey('project-url'),
              controller: _url,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Project address',
                hintText: 'https://gitlab.example.com/group/project',
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _askToken ? null : _submit(),
            ),
            if (_askToken) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('project-token'),
                controller: _token,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'Personal access token${host == null ? '' : ' for $host'}',
                  hintText: 'glpat-…',
                  helperText: 'Kept in the system keychain, never in the database or backups.',
                ),
                onSubmitted: (_) => _submit(),
              ),
              if (host != null) _TokenHelp(hostKey: host),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            if (_certificateError && host != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.upload_file),
                  label: const Text('Import the authority certificate…'),
                  onPressed: () async {
                    if (await importCertificate(context, widget.sync, host)) await _submit();
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          onPressed: _busy || host == null ? null : _submit,
          child: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Check and add'),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );
}
