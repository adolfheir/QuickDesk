import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api/signaling_api.dart';
import '../core/app_settings.dart';
import '../l10n/app_strings.dart';
import 'host_page.dart';
import 'remote/remote_page.dart';

/// Private servers share one directory across controllers.
class PrivateDirectoryPage extends StatefulWidget {
  const PrivateDirectoryPage({super.key});

  @override
  State<PrivateDirectoryPage> createState() => _PrivateDirectoryPageState();
}

class _PrivateDirectoryPageState extends State<PrivateDirectoryPage>
    with WidgetsBindingObserver {
  AppSettings? _settings;
  SignalingApi? _api;
  List<PrivateDevice> _devices = const [];
  String? _connecting;
  String? _error;
  bool _loading = true;
  bool _hostOpened = false;
  bool _showHost = false;
  int _generation = 0;
  late final Timer _refreshTimer;

  @override
  void initState() {
    super.initState();
    AppSettings.changes.addListener(_loadSettings);
    WidgetsBinding.instance.addObserver(this);
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _refreshVisibleDirectory();
      }
    });
    unawaited(_loadSettings());
  }

  @override
  void dispose() {
    _refreshTimer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    AppSettings.changes.removeListener(_loadSettings);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshVisibleDirectory();
  }

  void _refreshVisibleDirectory() {
    if (_api != null &&
        !_showHost &&
        ModalRoute.of(context)?.isCurrent == true) {
      unawaited(_refresh());
    }
  }

  Future<void> _loadSettings() async {
    final generation = ++_generation;
    try {
      final settings = await AppSettings.load();
      if (!mounted || generation != _generation) return;
      _settings = settings;
      if (!settings.configured) {
        setState(() {
          _api = null;
          _devices = const [];
          _loading = false;
          _error = null;
        });
        return;
      }
      if (!AppSettings.isSecureSignalingUrl(settings.signalingUrl)) {
        setState(() {
          _api = null;
          _devices = const [];
          _error = L10n.t('connect.secureServerRequired');
          _loading = false;
        });
        return;
      }
      final api =
          SignalingApi(settings.signalingUrl, apiKey: settings.apiKeyOrNull);
      setState(() {
        _api = api;
        _devices = const [];
        _error = null;
        _loading = true;
      });
      await _fetchDevices(api);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = L10n.t('directory.loadFailed');
        _loading = false;
      });
    }
  }

  Future<void> _refresh() async {
    if (_loading || _connecting != null) return;
    final api = _api;
    if (api == null) {
      await _loadSettings();
      return;
    }
    setState(() => _loading = true);
    await _fetchDevices(api);
  }

  Future<void> _fetchDevices(SignalingApi api) async {
    try {
      final devices = await api.getPrivateDevices();
      if (!mounted || !identical(_api, api)) return;
      setState(() {
        _devices = devices;
        _error = null;
      });
    } on SignalingApiException catch (error) {
      if (!mounted || !identical(_api, api)) return;
      setState(() {
        if (error.statusCode == 404) {
          _devices = const [];
          _error = L10n.t('directory.disabled');
        } else {
          if (error.statusCode == 401 || error.statusCode == 403) {
            _devices = const [];
          }
          _error = _apiError(error, 'directory.loadFailed');
        }
      });
    } catch (_) {
      if (!mounted || !identical(_api, api)) return;
      setState(() {
        _error = L10n.t('directory.loadFailed');
      });
    } finally {
      if (mounted && identical(_api, api)) setState(() => _loading = false);
    }
  }

  String _apiError(SignalingApiException error, String fallback) {
    if (error.statusCode == 401 || error.statusCode == 403) {
      return L10n.t('directory.passwordRejected');
    }
    if (error.code == 'HOST_OFFLINE') return L10n.t('connect.errHostOffline');
    if (error.code == 'DEVICE_NOT_FOUND') {
      return L10n.t('connect.errDeviceNotFound');
    }
    return L10n.t(fallback);
  }

  Future<void> _connect(PrivateDevice device) async {
    final api = _api;
    if (api == null || _connecting != null || !device.online) return;
    setState(() => _connecting = device.id);
    try {
      final ice = api.getIceServers();
      final session = await api.openPrivateSession(device.id);
      final iceServers = await ice;
      if (!mounted || !identical(_api, api)) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => RemotePage(
            signalingUrl: api.signalingWsUrl,
            deviceId: device.id,
            accessCode: session.accessCode,
            signalToken: session.signalToken,
            iceServers: iceServers,
            recordHistory: false,
          ),
        ),
      );
    } catch (cause) {
      if (!mounted || !identical(_api, api)) return;
      final message = cause is SignalingApiException
          ? _apiError(cause, 'directory.connectFailed')
          : L10n.t('directory.connectFailed');
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) {
        setState(() => _connecting = null);
        _refreshVisibleDirectory();
      }
    }
  }

  Future<void> _openSettings() async {
    final showHost = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _DirectorySettingsPage(
          settings: _settings?.configured == true ? _settings : null,
          allowHosting: _api != null && _error == null && !_loading,
        ),
      ),
    );
    if (!mounted || showHost != true) return;
    setState(() {
      _hostOpened = true;
      _showHost = true;
    });
  }

  void _closeHost() {
    setState(() => _showHost = false);
    _refreshVisibleDirectory();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_showHost,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _showHost) _closeHost();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: _showHost ? BackButton(onPressed: _closeHost) : null,
          title: Text(
              _showHost ? L10n.t('home.titleHost') : L10n.t('directory.title')),
          actions: _showHost
              ? null
              : [
                  IconButton(
                    tooltip: L10n.t('directory.refresh'),
                    icon: const Icon(Icons.refresh),
                    onPressed:
                        _loading || _connecting != null ? null : _refresh,
                  ),
                  IconButton(
                    tooltip: L10n.t('connect.serverSettings'),
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: _connecting == null ? _openSettings : null,
                  ),
                ],
        ),
        body: SafeArea(
          child: IndexedStack(
            index: _showHost ? 1 : 0,
            children: [
              _directory(),
              if (_hostOpened) const HostPage(privateDirectory: true),
            ],
          ),
        ),
      ),
    );
  }

  Widget _directory() {
    final api = _api;
    if (_settings?.configured == false) {
      return Center(
        child: FilledButton(
          onPressed: _openSettings,
          child: Text(L10n.t('connect.serverSettings')),
        ),
      );
    }
    if (api == null || _devices.isEmpty) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      return RefreshIndicator(
        onRefresh: _refresh,
        child: LayoutBuilder(
          builder: (context, constraints) => ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              SizedBox(
                height: constraints.maxHeight,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _error ?? L10n.t('directory.noDevices'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (_error != null)
            SliverToBoxAdapter(
              child: Padding(
                  padding: const EdgeInsets.all(16), child: Text(_error!)),
            ),
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 270,
                mainAxisExtent:
                    110 + MediaQuery.textScalerOf(context).scale(70),
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemCount: _devices.length,
              itemBuilder: (context, index) {
                final device = _devices[index];
                return _DeviceCard(
                  key: ValueKey((api, device.id)),
                  api: api,
                  device: device,
                  active: _connecting == device.id,
                  connect: device.online && _connecting == null
                      ? () => _connect(device)
                      : null,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _DeviceCard extends StatefulWidget {
  final SignalingApi api;
  final PrivateDevice device;
  final bool active;
  final VoidCallback? connect;

  const _DeviceCard({
    super.key,
    required this.api,
    required this.device,
    required this.active,
    this.connect,
  });

  @override
  State<_DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<_DeviceCard> {
  Future<Uint8List?>? _thumbnail;

  @override
  void initState() {
    super.initState();
    _loadThumbnail();
  }

  @override
  void didUpdateWidget(covariant _DeviceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.thumbnailUpdatedAt !=
        widget.device.thumbnailUpdatedAt) {
      _loadThumbnail();
    }
  }

  void _loadThumbnail() {
    _thumbnail = widget.device.thumbnailUpdatedAt == null
        ? null
        : widget.api.getPrivateThumbnail(widget.device.id);
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    final theme = Theme.of(context);
    final name = device.name.isNotEmpty && device.name != device.id
        ? device.name
        : (device.os.isNotEmpty ? device.os : L10n.t('directory.device'));
    final status = L10n.t(device.online ? 'account.online' : 'account.offline');
    final placeholder = Center(
      child: Icon(
        device.os.toLowerCase() == 'android'
            ? Icons.smartphone_outlined
            : Icons.desktop_windows_outlined,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.connect,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ColoredBox(
                color: theme.colorScheme.surfaceContainerHighest,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    FutureBuilder<Uint8List?>(
                      future: _thumbnail,
                      builder: (context, snapshot) {
                        final bytes = snapshot.data;
                        if (bytes == null) return placeholder;
                        return Image.memory(
                          bytes,
                          fit: BoxFit.contain,
                          excludeFromSemantics: true,
                          errorBuilder: (context, error, stack) => placeholder,
                        );
                      },
                    ),
                    if (widget.active)
                      const Center(child: CircularProgressIndicator()),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall),
                  Text('#${device.id} · $status',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DirectorySettingsPage extends StatefulWidget {
  final AppSettings? settings;
  final bool allowHosting;

  const _DirectorySettingsPage({this.settings, required this.allowHosting});

  @override
  State<_DirectorySettingsPage> createState() => _DirectorySettingsPageState();
}

class _DirectorySettingsPageState extends State<_DirectorySettingsPage> {
  late final _url = TextEditingController(text: widget.settings?.signalingUrl);
  late final _password = TextEditingController(text: widget.settings?.apiKey);
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    final address = _url.text.trim();
    final url = AppSettings.normalizeSignalingUrl(
        address.isEmpty || address.contains('://') ? address : 'wss://$address');
    if (url == null) {
      setState(() => _error = L10n.t('connect.secureServerRequired'));
      return;
    }
    if (_password.text.trim().isEmpty) {
      setState(() => _error = L10n.t('directory.passwordRequired'));
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await AppSettings.save(signalingUrl: url, apiKey: _password.text);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = L10n.t('directory.saveFailed');
        _saving = false;
      });
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(L10n.t('connect.serverSettings'))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TextField(
              controller: _url,
              enabled: !_saving,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                  labelText: L10n.t('connect.serverUrl'), errorText: _error),
              onChanged: (_) {
                if (_url.text.trim() != widget.settings?.signalingUrl) {
                  _password.clear();
                }
              },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              enabled: !_saving,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration:
                  InputDecoration(labelText: L10n.t('directory.password')),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(L10n.t('account.save')),
            ),
            if (defaultTargetPlatform == TargetPlatform.android &&
                widget.allowHosting)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.cast_connected),
                title: Text(L10n.t('home.titleHost')),
                onTap: _saving ? null : () => Navigator.of(context).pop(true),
              ),
          ],
        ),
      ),
    );
  }
}
