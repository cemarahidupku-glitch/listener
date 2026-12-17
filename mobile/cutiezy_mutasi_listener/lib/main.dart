import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const apiBase = 'https://api.cutiezy.id';
const native = MethodChannel('id.cutiezy.listener/native');

void main() => runApp(const CutiezyListenerApp());

class CutiezyListenerApp extends StatelessWidget {
  const CutiezyListenerApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Cutiezy Listener',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff4f46e5)),
          scaffoldBackgroundColor: const Color(0xfff4f6fb),
          useMaterial3: true,
        ),
        home: const ListenerHomePage(),
      );
}

class ListenerHomePage extends StatefulWidget {
  const ListenerHomePage({super.key});

  @override
  State<ListenerHomePage> createState() => _ListenerHomePageState();
}

class _ListenerHomePageState extends State<ListenerHomePage>
    with WidgetsBindingObserver {
  List<Map<String, String>> apps = [];
  String? token;
  String? deviceId;
  String? selectedPackage;
  String? selectedName;
  String message = 'Hubungkan akun Cutiezy untuk mulai.';
  int? activeRequestId;
  String? requestStatus;
  bool notificationAccess = false;
  bool busy = false;
  bool listenerEnabled = false;
  bool pollInFlight = false;
  Timer? pollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    native.setMethodCallHandler(_nativeCallHandler);
    _load();
  }

  Future<void> _load() async {
    try {
      final stored = await native.invokeMapMethod<String, dynamic>('getConfig') ?? {};
      final appRows = await native.invokeListMethod<dynamic>('getLaunchableApps') ?? [];
      final initialLink = await native.invokeMethod<String>('getInitialLink');
      if (!mounted) return;
      setState(() {
        token = stored['token'] as String?;
        deviceId = stored['device_id'] as String?;
        selectedPackage = stored['package_name'] as String?;
        listenerEnabled = stored['enabled'] == true;
        apps = appRows
            .whereType<Map>()
            .map((row) => {
                  'label': '${row['label'] ?? row['package_name'] ?? ''}',
                  'package_name': '${row['package_name'] ?? ''}',
                })
            .where((row) => row['package_name']!.isNotEmpty)
            .toList()
          ..sort((a, b) => a['label']!.toLowerCase().compareTo(b['label']!.toLowerCase()));
        selectedName = apps
            .where((app) => app['package_name'] == selectedPackage)
            .map((app) => app['label'])
            .firstOrNull;
        if (token != null && token!.isNotEmpty) message = 'Akun Cutiezy sudah terhubung.';
      });
      await _refreshPermission();
      if (initialLink != null) await _handleLink(initialLink);
      if (listenerEnabled && token != null) _startPolling();
    } on PlatformException catch (error) {
      if (mounted) setState(() => message = 'Gagal memuat pengaturan Android: ${error.message}');
    }
  }

  Future<void> _nativeCallHandler(MethodCall call) async {
    if (call.method == 'authLink' && call.arguments is String) {
      await _handleLink(call.arguments as String);
    }
  }

  Future<void> _handleLink(String link) async {
    final uri = Uri.tryParse(link);
    final newToken = uri?.queryParameters['user_token'];
    if (uri?.scheme != 'cutiezy' || uri?.host != 'auth' || newToken == null || newToken.isEmpty) return;
    final current = await native.invokeMapMethod<String, dynamic>('getConfig') ?? {};
    final resolvedDeviceId = current['device_id'] as String? ?? _newDeviceId();
    await native.invokeMethod('saveConfig', {
      'token': newToken,
      'api_base': apiBase,
      'device_id': resolvedDeviceId,
      'device_name': current['device_name'] ?? 'Android Listener',
      'package_name': current['package_name'] ?? '',
      'enabled': current['enabled'] == true,
    });
    if (!mounted) return;
    setState(() {
      token = newToken;
      deviceId = resolvedDeviceId;
      message = 'Akun terhubung. Pilih aplikasi bank/e-wallet yang akan dipantau.';
    });
  }

  String _newDeviceId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  Future<void> _refreshPermission() async {
    final granted = await native.invokeMethod<bool>('hasNotificationAccess') ?? false;
    if (mounted) setState(() => notificationAccess = granted);
  }

  Future<void> _connect() async {
    await native.invokeMethod('openConnectPage', apiBase);
    if (mounted) setState(() => message = 'Login di browser HP, lalu tekan “Buka Aplikasi Cutiezy”.');
  }

  Future<void> _openListenerPage() async {
    await native.invokeMethod('openListenerPage', apiBase);
  }

  Future<void> _openNotificationSettings() async {
    final consent = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Izin akses notifikasi'),
        content: const Text(
          'Jika Anda melanjutkan, Android akan membuka pengaturan izin. Setelah Anda mengaktifkannya dan menyiapkan listener, aplikasi hanya memeriksa notifikasi dari aplikasi yang dipilih ketika ada permintaan aktif dari web atau API. Saat itu, teks notifikasi transaksi dikirim melalui HTTPS ke server Cutiezy lalu diteruskan sementara ke layanan AI yang diatur admin; Cutiezy tidak menyimpan teks mentah. Kode OTP dan notifikasi keamanan disaring. Anda tetap dapat menolak atau mencabut izin dari pengaturan Android.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Lanjut ke pengaturan')),
        ],
      ),
    );
    if (consent != true || !mounted) return;
    await native.invokeMethod('openNotificationSettings');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await _refreshPermission();
  }

  Future<Map<String, dynamic>> _api(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    if (token == null || token!.isEmpty) throw Exception('Hubungkan akun Cutiezy terlebih dahulu.');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final uri = Uri.parse('$apiBase$path');
      final request = method == 'POST' ? await client.postUrl(uri) : await client.getUrl(uri);
      request.headers.set('X-User-Token', token!);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(const Duration(seconds: 40));
      final text = await response.transform(utf8.decoder).join();
      final data = jsonDecode(text);
      if (data is! Map<String, dynamic>) throw Exception('Respons server tidak valid.');
      if (response.statusCode < 200 || response.statusCode >= 300 || data['ok'] == false) {
        throw Exception('${data['message'] ?? 'Permintaan gagal.'}');
      }
      return data;
    } finally {
      client.close(force: true);
    }
  }

  /// This only registers the device. It does not create a mutation request.
  Future<void> _prepareListener() async {
    if (selectedPackage == null || selectedPackage!.isEmpty) {
      setState(() => message = 'Pilih aplikasi bank atau e-wallet dahulu.');
      return;
    }
    if (!notificationAccess) {
      setState(() => message = 'Aktifkan izin Android sendiri setelah membaca penjelasannya.');
      return;
    }
    setState(() {
      busy = true;
      message = 'Menyiapkan perangkat untuk permintaan dari web…';
    });
    try {
      final id = deviceId ?? _newDeviceId();
      await native.invokeMethod('saveConfig', {
        'token': token,
        'api_base': apiBase,
        'device_id': id,
        'device_name': 'Android Listener',
        'package_name': selectedPackage,
        'enabled': true,
      });
      await _api('/api/app/listener/device', method: 'POST', body: {
        'device_id': id,
        'device_name': 'Android Listener',
        'package_name': selectedPackage,
        'enabled': true,
      });
      try { await native.invokeMethod('refreshListener'); } catch (_) {}
      if (!mounted) return;
      setState(() {
        deviceId = id;
        listenerEnabled = true;
        message = 'Perangkat siap. Buka halaman web, pilih akun mutasi, lalu mulai tes. Tanpa permintaan aktif, isi notifikasi tidak diperiksa.';
      });
      _startPolling();
    } catch (error) {
      if (mounted) setState(() => message = 'Gagal menyiapkan perangkat: $error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _startPolling() {
    pollTimer?.cancel();
    _poll();
    pollTimer = Timer.periodic(const Duration(seconds: 5), (_) => _poll());
  }

  Future<void> _poll() async {
    if (token == null || deviceId == null || !listenerEnabled || pollInFlight) return;
    pollInFlight = true;
    try {
      final result = await _api('/api/app/listener/status?device_id=${Uri.encodeQueryComponent(deviceId!)}');
      final device = result['device'] as Map<String, dynamic>?;
      final requests = (result['requests'] as List<dynamic>? ?? []).whereType<Map<String, dynamic>>();
      final current = requests.where((row) => row['status'] == 'pending' || row['status'] == 'processing').firstOrNull ??
          requests.where((row) => row['id'] == activeRequestId).firstOrNull;
      if (!mounted) return;
      setState(() {
        if (current != null) {
          activeRequestId = current['id'] as int?;
          requestStatus = '${current['status']}';
          if (requestStatus == 'processing') {
            message = 'AI sedang membaca notifikasi dari permintaan aktif.';
          } else {
            message = 'Permintaan tes aktif untuk ${current['account_name'] ?? 'akun pilihan'}. Setelah permintaan aktif, notifikasi aplikasi sumber dapat dibaca.';
          }
        } else if (device != null && device['online'] == true) {
          activeRequestId = null;
          requestStatus = null;
          message = 'Perangkat siap menunggu permintaan web. Isi notifikasi tidak diperiksa saat menunggu.';
        } else {
          message = 'Listener belum mengirim sinyal. Periksa koneksi dan izin notifikasi Android.';
        }
        if (requests.any((row) => row['id'] == activeRequestId && row['status'] == 'matched')) {
          requestStatus = 'matched';
          message = 'Transaksi berhasil dibaca AI dan dimasukkan ke mutasi.';
        }
      });
    } catch (_) {
      if (mounted && listenerEnabled) setState(() => message = 'Belum tersambung ke server. Listener mencoba lagi.');
    } finally {
      pollInFlight = false;
    }
  }

  Future<void> _stopListener() async {
    setState(() => busy = true);
    try {
      if (activeRequestId != null && (requestStatus == 'pending' || requestStatus == 'processing')) {
        await _api('/api/app/listener/cancel', method: 'POST', body: {'id': activeRequestId});
      }
      await _api('/api/app/listener/device', method: 'POST', body: {
        'device_id': deviceId,
        'device_name': 'Android Listener',
        'package_name': selectedPackage,
        'enabled': false,
      });
      await native.invokeMethod('saveConfig', {
        'token': token,
        'api_base': apiBase,
        'device_id': deviceId,
        'device_name': 'Android Listener',
        'package_name': selectedPackage ?? '',
        'enabled': false,
      });
      pollTimer?.cancel();
      if (mounted) {
        setState(() {
          listenerEnabled = false;
          requestStatus = 'cancelled';
          activeRequestId = null;
          message = 'Listener dihentikan. APK tidak membaca isi notifikasi.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => message = 'Gagal menghentikan listener: $error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermission();
      if (listenerEnabled) _poll();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final linked = token != null && token!.isNotEmpty;
    final hasSelectedApp = apps.any((app) => app['package_name'] == selectedPackage);
    return Scaffold(
      appBar: AppBar(title: const Text('Cutiezy Listener', style: TextStyle(fontWeight: FontWeight.w800)), backgroundColor: Colors.white),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(color: const Color(0xff111827), borderRadius: BorderRadius.circular(24)),
              child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('CEK MUTASI ANDROID', style: TextStyle(color: Color(0xffa5b4fc), fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                SizedBox(height: 10),
                Text('Baca mutasi hanya saat diminta', style: TextStyle(color: Colors.white, fontSize: 22, height: 1.2, fontWeight: FontWeight.w800)),
                SizedBox(height: 8),
                Text('Pilih aplikasi sumber di HP. Pilih akun mutasi dan mulai tes dari halaman web.', style: TextStyle(color: Color(0xffcbd5e1), height: 1.5)),
              ]),
            ),
            const SizedBox(height: 14),
            _sectionCard(
              title: 'Cara kerja',
              body: 'Perangkat hanya didaftarkan di sini. Permintaan dibuat dari web atau API. Tanpa permintaan aktif, APK tidak membuka isi notifikasi. Saat permintaan aktif, teks notifikasi dikirim melalui HTTPS ke AI yang diatur admin, lalu hasil transaksi masuk ke mutasi.',
              child: const Text('Cara ini lebih hemat karena tidak melakukan inquiry mutasi berkala, tetapi hanya berjalan jika aplikasi sumber mengirim notifikasi transaksi.', style: TextStyle(color: Color(0xff475569), height: 1.5)),
            ),
            const SizedBox(height: 14),
            _statusCard(linked),
            const SizedBox(height: 14),
            if (!linked)
              _sectionCard(
                title: '1. Hubungkan akun Cutiezy',
                body: 'Login di situs Cutiezy. Izin notifikasi tidak dibuka otomatis saat login.',
                child: FilledButton.icon(onPressed: busy ? null : _connect, icon: const Icon(Icons.link), label: const Text('Hubungkan melalui browser')),
              )
            else ...[
              _sectionCard(
                title: '2. Pilih aplikasi notifikasi',
                body: 'Pilih aplikasi bank/e-wallet yang sesuai dengan akun yang nantinya dipilih di web.',
                child: DropdownButtonFormField<String>(
                  value: hasSelectedApp ? selectedPackage : null,
                  isExpanded: true,
                  decoration: const InputDecoration(border: OutlineInputBorder(), labelText: 'Aplikasi di HP'),
                  items: apps.map((app) => DropdownMenuItem(value: app['package_name'], child: Text(app['label']!, overflow: TextOverflow.ellipsis))).toList(),
                  onChanged: listenerEnabled ? null : (value) {
                    setState(() {
                      selectedPackage = value;
                      selectedName = apps.where((app) => app['package_name'] == value).map((app) => app['label']).firstOrNull;
                    });
                  },
                ),
              ),
              const SizedBox(height: 12),
              _sectionCard(
                title: '3. Aktifkan izin Android sendiri',
                body: notificationAccess ? 'Izin akses notifikasi sudah aktif.' : 'Pengaturan Android hanya dibuka setelah Anda meninjau keterangan dan menekan tombol lanjut.',
                child: OutlinedButton.icon(
                  onPressed: busy ? null : _openNotificationSettings,
                  icon: Icon(notificationAccess ? Icons.check_circle : Icons.notifications_active),
                  label: Text(notificationAccess ? 'Tinjau izin notifikasi' : 'Baca keterangan dan pilih izin'),
                ),
              ),
              const SizedBox(height: 12),
              _sectionCard(
                title: '4. Siapkan untuk permintaan web',
                body: listenerEnabled ? 'Perangkat terdaftar. Buka halaman web untuk memilih akun dan mulai tes.' : 'Tombol ini hanya mendaftarkan perangkat. Tombol ini tidak memulai pembacaan mutasi.',
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (listenerEnabled)
                    OutlinedButton.icon(onPressed: busy ? null : _stopListener, icon: const Icon(Icons.stop_circle_outlined), label: const Text('Hentikan listener'))
                  else
                    FilledButton.icon(
                      onPressed: busy || !notificationAccess || selectedPackage == null ? null : _prepareListener,
                      icon: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.phonelink_setup),
                      label: Text(busy ? 'Menyiapkan…' : 'Siapkan perangkat'),
                    ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(onPressed: busy ? null : _openListenerPage, icon: const Icon(Icons.open_in_browser), label: const Text('Buka halaman pilih akun dan tes')),
                ]),
              ),
            ],
            const SizedBox(height: 14),
            _sectionCard(
              title: 'Privasi dan keamanan',
              body: 'Tidak meminta PIN layar, PIN bank, kata sandi, atau OTP. Isi notifikasi hanya dikirim selama permintaan aktif; Cutiezy tidak menyimpan teks mentah. Anda dapat menghentikan listener atau mencabut izin Android kapan saja.',
              child: const Text('Jika Android menyembunyikan isi notifikasi saat layar terkunci, buka kunci HP sendiri. APK tidak membuka aplikasi bank/e-wallet dan tidak meminta kredensial.', style: TextStyle(color: Color(0xff475569), height: 1.5)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusCard(bool linked) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: const Color(0xffe2e8f0)), borderRadius: BorderRadius.circular(18)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(listenerEnabled ? Icons.sensors : (linked ? Icons.verified_user_outlined : Icons.info_outline), color: listenerEnabled ? Colors.green : const Color(0xff4f46e5)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(listenerEnabled ? 'Perangkat siap' : (linked ? 'Akun terhubung' : 'Belum terhubung'), style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(message, style: const TextStyle(color: Color(0xff64748b), height: 1.4)),
          ])),
        ]),
      );

  Widget _sectionCard({required String title, required String body, required Widget child}) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: const Color(0xffe2e8f0)), borderRadius: BorderRadius.circular(18)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xff0f172a))),
          const SizedBox(height: 5),
          Text(body, style: const TextStyle(color: Color(0xff64748b), height: 1.5)),
          const SizedBox(height: 12),
          child,
        ]),
      );
}
