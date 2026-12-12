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
  final amountController = TextEditingController();
  final amountFocus = FocusNode();
  List<Map<String, String>> apps = [];
  String? token;
  String? deviceId;
  String? selectedPackage;
  String? selectedName;
  String message = 'Hubungkan akun Cutiezy untuk mulai.';
  int? activeRequestId;
  String? requestStatus;
  DateTime? requestExpiry;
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
    if (uri?.scheme != 'cutiezy' || uri?.host != 'auth' || newToken == null || newToken.isEmpty) {
      return;
    }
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
      message = 'Akun terhubung. Pilih aplikasi sumber notifikasi.';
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

  Future<void> _openNotificationSettings() async {
    final consent = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Izin akses notifikasi'),
        content: const Text(
          'Jika Anda melanjutkan, Android akan membuka pengaturan izin. Setelah Anda mengaktifkannya, Cutiezy Listener dapat membaca notifikasi dari aplikasi yang Anda pilih saat ada permintaan cek aktif. Teks notifikasi diproses di HP; hanya nominal yang cocok dan metadata minimum dikirim ke server. Anda tetap dapat membatalkan atau menolak izin di pengaturan Android.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Lanjut ke pengaturan'),
          ),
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
      final response = await request.close().timeout(const Duration(seconds: 18));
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

  Future<void> _startRequest() async {
    final amount = int.tryParse(amountController.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
    if (amount < 1 || amount > 50000000) {
      setState(() => message = 'Masukkan nominal antara Rp1 dan Rp50.000.000.');
      return;
    }
    if (selectedPackage == null || selectedPackage!.isEmpty) {
      setState(() => message = 'Pilih aplikasi bank atau e-wallet dahulu.');
      return;
    }
    if (!notificationAccess) {
      setState(() => message = 'Izin belum diberikan. Tinjau penjelasan lalu tekan tombol izin jika Anda setuju.');
      return;
    }
    setState(() {
      busy = true;
      message = 'Mengaktifkan listener dan membuat permintaan…';
    });
    try {
      final id = deviceId ?? _newDeviceId();
      final appName = selectedName ?? selectedPackage!;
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
      final created = await _api('/api/app/listener/request', method: 'POST', body: {
        'device_id': id,
        'package_name': selectedPackage,
        'amount': amount,
      });
      try {
        await native.invokeMethod('refreshListener');
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        deviceId = id;
        activeRequestId = created['id'] as int?;
        requestStatus = 'pending';
        requestExpiry = DateTime.now().add(Duration(seconds: created['expires_in'] as int? ?? 1800));
        listenerEnabled = true;
        message = 'Sedang menunggu notifikasi masuk dari $appName.';
      });
      _startPolling();
      amountFocus.unfocus();
    } catch (error) {
      if (mounted) setState(() => message = 'Gagal memulai: $error');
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
    if (token == null || deviceId == null || !listenerEnabled) return;
    if (pollInFlight) return;
    pollInFlight = true;
    try {
      final result = await _api('/api/app/listener/status?device_id=${Uri.encodeQueryComponent(deviceId!)}');
      final device = result['device'] as Map<String, dynamic>?;
      final requests = (result['requests'] as List<dynamic>? ?? []).whereType<Map<String, dynamic>>();
      final current = requests.where((row) => row['id'] == activeRequestId).firstOrNull ??
          (activeRequestId == null ? requests.firstOrNull : null);
      if (!mounted) return;
      setState(() {
        if (device != null && device['online'] == true) {
          message = current?['status'] == 'matched'
              ? 'Nominal cocok. Buka Telegram untuk melihat pemberitahuan.'
              : 'Listener aktif · menunggu notifikasi masuk.';
        } else if (device != null) {
          message = 'Listener belum mengirim sinyal. Periksa koneksi dan izin notifikasi.';
        }
        if (current != null) {
          activeRequestId ??= current['id'] as int?;
          requestStatus = '${current['status']}';
          if (current['status'] == 'matched') {
            message = 'Nominal cocok. Buka Telegram untuk melihat pemberitahuan.';
          }
        } else if (activeRequestId != null && requestStatus == 'pending' &&
            requestExpiry != null && DateTime.now().isAfter(requestExpiry!)) {
          requestStatus = 'expired';
          message = 'Waktu tunggu habis. Buat permintaan baru jika perlu.';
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
      if (activeRequestId != null && requestStatus == 'pending') {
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
          message = 'Listener dihentikan.';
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
    amountController.dispose();
    amountFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final linked = token != null && token!.isNotEmpty;
    final hasSelectedApp = apps.any((app) => app['package_name'] == selectedPackage);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cutiezy Listener', style: TextStyle(fontWeight: FontWeight.w800)),
        backgroundColor: Colors.white,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xff111827),
                borderRadius: BorderRadius.circular(24),
              ),
              child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('CEK MUTASI ANDROID', style: TextStyle(color: Color(0xffa5b4fc), fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                SizedBox(height: 10),
                Text('Cocokkan uang masuk dari notifikasi', style: TextStyle(color: Colors.white, fontSize: 22, height: 1.2, fontWeight: FontWeight.w800)),
                SizedBox(height: 8),
                Text('Pilih aplikasi, masukkan nominal, lalu biarkan HP menerima notifikasinya.', style: TextStyle(color: Color(0xffcbd5e1), height: 1.5)),
              ]),
            ),
            const SizedBox(height: 14),
            _sectionCard(
              title: 'Lebih hemat, tetapi bergantung pada notifikasi',
              body: 'Metode ini mencocokkan notifikasi dari aplikasi bank/e-wallet di HP, jadi tidak melakukan pengecekan berulang ke provider. Kalau aplikasi sumber tidak mengirim notifikasi transaksi, notifikasi dimatikan, atau nominal disembunyikan, transaksi tidak terdeteksi.',
              child: const Text('Pastikan notifikasi transaksi untuk aplikasi pilihan aktif di pengaturan Android.', style: TextStyle(color: Color(0xff475569), height: 1.5)),
            ),
            const SizedBox(height: 14),
            _statusCard(linked),
            const SizedBox(height: 14),
            if (!linked)
              _sectionCard(
                title: '1. Hubungkan akun Cutiezy',
                body: 'Login di situs Cutiezy. Token sambungan disimpan terenkripsi di HP.',
                child: FilledButton.icon(
                  onPressed: busy ? null : _connect,
                  icon: const Icon(Icons.link),
                  label: const Text('Hubungkan melalui browser'),
                ),
              )
            else ...[
              _sectionCard(
                title: '2. Pilih sumber notifikasi',
                body: 'Pilih aplikasi bank/e-wallet yang mengirim pemberitahuan transaksi.',
                child: DropdownButtonFormField<String>(
                  value: hasSelectedApp ? selectedPackage : null,
                  isExpanded: true,
                  decoration: const InputDecoration(border: OutlineInputBorder(), labelText: 'Aplikasi di HP'),
                  items: apps.map((app) => DropdownMenuItem(
                    value: app['package_name'],
                    child: Text(app['label']!, overflow: TextOverflow.ellipsis),
                  )).toList(),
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
                title: '3. Izinkan akses notifikasi',
                body: notificationAccess
                    ? 'Akses Android sudah aktif untuk Cutiezy Listener.'
                    : 'Izin tidak dibuka otomatis saat login. Tinjau penjelasan terlebih dahulu; pengaturan Android hanya dibuka jika Anda menekan tombol lanjut.',
                child: OutlinedButton.icon(
                  onPressed: _openNotificationSettings,
                  icon: Icon(notificationAccess ? Icons.check_circle : Icons.notifications_active),
                  label: Text(notificationAccess ? 'Izin notifikasi aktif' : 'Tinjau izin notifikasi'),
                ),
              ),
              const SizedBox(height: 12),
              _sectionCard(
                title: '4. Minta pengecekan',
                body: 'Masukkan nominal persis. Permintaan menunggu maksimal 30 menit.',
                child: Column(children: [
                  TextField(
                    controller: amountController,
                    focusNode: amountFocus,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    enabled: !listenerEnabled,
                    decoration: const InputDecoration(prefixText: 'Rp ', labelText: 'Nominal transaksi', border: OutlineInputBorder(), hintText: 'contoh: 50000'),
                  ),
                  const SizedBox(height: 12),
                  if (listenerEnabled)
                    SizedBox(width: double.infinity, child: OutlinedButton.icon(
                      onPressed: busy ? null : _stopListener,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: Text(requestStatus == 'matched' ? 'Matikan listener' : 'Hentikan listener'),
                    ))
                  else
                    SizedBox(width: double.infinity, child: FilledButton.icon(
                      onPressed: busy || !notificationAccess ? null : _startRequest,
                      icon: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.search),
                      label: Text(busy ? 'Memproses…' : 'Mulai cek mutasi'),
                    )),
                ]),
              ),
            ],
            const SizedBox(height: 14),
            _sectionCard(
              title: 'Privasi dan keamanan',
              body: 'PIN layar, PIN bank, OTP, dan kata sandi tidak pernah diminta. Notifikasi diperiksa lokal di HP; hanya nominal yang cocok dengan permintaan aktif dikirim ke server. Notifikasi Telegram memberi tahu saat cocok atau listener offline.',
              child: const Text('Jika Android menyembunyikan isi notifikasi saat layar terkunci, buka kunci HP secara manual. Tidak perlu mengganti jenis kunci layar.', style: TextStyle(color: Color(0xff475569), height: 1.5)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusCard(bool linked) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: const Color(0xffe2e8f0)),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(listenerEnabled ? Icons.sensors : (linked ? Icons.verified_user_outlined : Icons.info_outline), color: listenerEnabled ? Colors.green : const Color(0xff4f46e5)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(listenerEnabled ? 'Listener aktif' : (linked ? 'Akun terhubung' : 'Belum terhubung'), style: const TextStyle(fontWeight: FontWeight.w800)),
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
          Text(body, style: const TextStyle(color: Color(0xff64748b), height: 1.45, fontSize: 13)),
          const SizedBox(height: 12),
          child,
        ]),
      );
}

extension FirstOrNullExtension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
