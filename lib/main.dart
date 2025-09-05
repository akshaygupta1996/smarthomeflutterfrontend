import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:fl_chart/fl_chart.dart';

void main() {
  runApp(const SmartHomeApp());
}

const String baseUrl = "https://smarthomebackend-xliu.onrender.com"; // change if needed

class SmartHomeApp extends StatelessWidget {
  const SmartHomeApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Smart Home',
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const OnePageApp(),
      debugShowCheckedModeBanner: false,
    );
  }
}

class OnePageApp extends StatefulWidget {
  const OnePageApp({super.key});
  @override
  State<OnePageApp> createState() => _OnePageAppState();
}

class _OnePageAppState extends State<OnePageApp> {
  // Auth state
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _firstCtrl = TextEditingController();
  final _lastCtrl = TextEditingController();
  bool _registerMode = false;
  String? _accessToken;
  String? _refreshToken;
  Map<String, dynamic>? _user;

  // Devices & telemetry
  List<Device> _devices = [];
  Device? _selectedDevice;
  bool _loadingDevices = false;
  bool _loadingReadings = false;
  Map<DateTime, double> _dailyTotals = {}; // last 7 days summed
  String? _apiError;

  // Chat
  final _queryCtrl = TextEditingController();
  String? _assistantText;
  String? _conversationId;
  bool _queryLoading = false;
  Timer? _queryStatusTimer;
  int _queryStage = 0;
  final List<String> _queryStages = const [
    "Thinking…",
    "Reading data…",
    "Almost there…"
  ];

  // Helpers
  Map<String, String> _authHeaders() => _accessToken == null
      ? {'Content-Type': 'application/json'}
      : {
    'Content-Type': 'application/json',
    'Authorization': 'Bearer $_accessToken',
  };

  // Login / Register
  Future<void> _login() async {
    setState(() => _apiError = null);
    final url = Uri.parse('$baseUrl/api/auth/login/');
    final body = jsonEncode({
      'email': _emailCtrl.text.trim(),
      'password': _passwordCtrl.text,
    });
    final res = await http.post(url, headers: {'Content-Type': 'application/json'}, body: body);
    if (res.statusCode == 200) {
      final j = jsonDecode(res.body);
      setState(() {
        _accessToken = j['access'];
        _refreshToken = j['refresh'];
        _user = j['user'];
      });
      await _loadDevices();
    } else {
      setState(() => _apiError = res.body.isNotEmpty ? res.body : 'Login failed');
    }
  }

  Future<void> _register() async {
    setState(() => _apiError = null);
    final url = Uri.parse('$baseUrl/api/auth/register/');
    final body = jsonEncode({
      'email': _emailCtrl.text.trim(),
      'username': _usernameCtrl.text.trim(),
      'password': _passwordCtrl.text,
      'password_confirm': _passwordCtrl.text,
      'first_name': _firstCtrl.text.trim(),
      'last_name': _lastCtrl.text.trim(),
    });
    final res = await http.post(url, headers: {'Content-Type': 'application/json'}, body: body);
    if (res.statusCode == 201) {
      final j = jsonDecode(res.body);
      setState(() {
        _accessToken = j['access'];
        _refreshToken = j['refresh'];
        _user = j['user'];
      });
      await _loadDevices();
    } else {
      setState(() => _apiError = res.body.isNotEmpty ? res.body : 'Registration failed');
    }
  }

  // Devices
  Future<void> _loadDevices() async {
    if (_accessToken == null) return;
    setState(() {
      _loadingDevices = true;
      _apiError = null;
    });
    final url = Uri.parse('$baseUrl/api/telemetry/devices/');
    final res = await http.get(url, headers: _authHeaders());
    if (res.statusCode == 200) {
      final j = jsonDecode(res.body);
      final List list = j is List ? j : j['results'] ?? [];
      _devices = list.map((e) => Device.fromJson(e)).toList();
      _selectedDevice ??= _devices.isNotEmpty ? _devices.first : null;
      setState(() {});
      if (_selectedDevice != null) {
        await _loadReadingsForLast7Days(_selectedDevice!);
      }
    } else {
      setState(() => _apiError = 'Failed to load devices: ${res.statusCode}');
    }
    setState(() => _loadingDevices = false);
  }

  // Telemetry readings → group by day
  Future<void> _loadReadingsForLast7Days(Device device) async {
    setState(() {
      _loadingReadings = true;
      _apiError = null;
    });

    final now = DateTime.now().toUtc();
    final start = now.subtract(const Duration(days: 7));
    final startIso = start.toIso8601String();
    final endIso = now.toIso8601String();

    final url = Uri.parse(
      '$baseUrl/api/telemetry/readings/?device_id=${device.id}&start_date=$startIso&end_date=$endIso',
    );

    try {
      final res = await http.get(url, headers: _authHeaders());
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final List list = data is List ? data : (data['results'] ?? []);

        // Build map from API's aggregated response
        final Map<DateTime, double> totals = {};

        // Fill last 7 days with 0 by default
        for (int i = 6; i >= 0; i--) {
          final d = DateTime.now().toLocal().subtract(Duration(days: i));
          final day = DateTime(d.year, d.month, d.day);
          totals[day] = 0.0;
        }

        // Apply API values
        for (final row in list) {
          final dateStr = row['date'] as String?;
          final total = (row['total_energy'] as num?)?.toDouble() ?? 0.0;
          if (dateStr != null && dateStr.isNotEmpty) {
            // API returns 'YYYY-MM-DD' → parse local midnight
            final dt = DateTime.parse(dateStr).toLocal();
            final day = DateTime(dt.year, dt.month, dt.day);
            if (totals.containsKey(day)) {
              totals[day] = total;
            }
          }
        }

        // sort by day
        final keys = totals.keys.toList()..sort();
        final sorted = {for (final k in keys) k: totals[k]!};

        setState(() => _dailyTotals = sorted);
      } else {
        setState(() => _apiError = 'Failed to load readings: ${res.statusCode}');
      }
    } catch (_) {
      setState(() => _apiError = 'Network error');
    } finally {
      setState(() => _loadingReadings = false);
    }
  }


  // Chat: process query (with rotating loading messages)
  Future<void> _sendQuery() async {
    if (_accessToken == null) return;
    final url = Uri.parse('$baseUrl/api/chat/query/');
    final body = {
      'query': _queryCtrl.text.trim(),
      if (_conversationId != null) 'conversation_id': _conversationId,
    };

    // Start loading messages
    setState(() {
      _queryLoading = true;
      _queryStage = 0;
      _assistantText = _queryStages[_queryStage];
    });
    _queryStatusTimer?.cancel();
    _queryStatusTimer = Timer.periodic(const Duration(milliseconds: 900), (_) {
      if (!_queryLoading) return;
      setState(() {
        _queryStage = (_queryStage + 1) % _queryStages.length;
        _assistantText = _queryStages[_queryStage];
      });
    });

    try {
      final res = await http.post(url, headers: _authHeaders(), body: jsonEncode(body));
      if (res.statusCode == 200) {
        final j = jsonDecode(res.body);
        setState(() {
          _conversationId = j['conversation_id'];
          _assistantText = (j['assistant_message']?['content'] as String?) ?? 'OK';
        });
      } else {
        setState(() => _assistantText = 'Query failed: ${res.statusCode}');
      }
    } catch (e) {
      setState(() => _assistantText = 'Network error');
    } finally {
      _queryLoading = false;
      _queryStatusTimer?.cancel();
    }
  }

  void _logout() {
    setState(() {
      _accessToken = null;
      _refreshToken = null;
      _user = null;
      _devices = [];
      _selectedDevice = null;
      _dailyTotals = {};
      _assistantText = null;
      _conversationId = null;
      _apiError = null;
    });
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _usernameCtrl.dispose();
    _firstCtrl.dispose();
    _lastCtrl.dispose();
    _queryCtrl.dispose();
    _queryStatusTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _accessToken != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Smart Home Dashboard'),
        // seed icon removed; logout moved to sidebar
      ),
      body: loggedIn ? _buildDashboard() : _buildAuth(),
    );
  }

  Widget _buildAuth() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Text(_registerMode ? 'Create Account' : 'Login',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              TextField(controller: _emailCtrl, decoration: const InputDecoration(labelText: 'Email')),
              const SizedBox(height: 8),
              if (_registerMode)
                TextField(controller: _usernameCtrl, decoration: const InputDecoration(labelText: 'Username')),
              if (_registerMode) const SizedBox(height: 8),
              if (_registerMode)
                Row(
                  children: [
                    Expanded(
                      child: TextField(controller: _firstCtrl, decoration: const InputDecoration(labelText: 'First name')),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(controller: _lastCtrl, decoration: const InputDecoration(labelText: 'Last name')),
                    ),
                  ],
                ),
              const SizedBox(height: 8),
              TextField(
                controller: _passwordCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password'),
              ),
              const SizedBox(height: 12),
              if (_apiError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8.0),
                  child: Text(_apiError!, style: const TextStyle(color: Colors.red)),
                ),
              Row(
                children: [
                  ElevatedButton(
                    onPressed: _registerMode ? _register : _login,
                    child: Text(_registerMode ? 'Register' : 'Login'),
                  ),
                  const SizedBox(width: 12),
                  TextButton(
                    onPressed: () => setState(() => _registerMode = !_registerMode),
                    child: Text(_registerMode ? 'Have an account? Login' : 'New here? Register'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDashboard() {
    return Row(
      children: [
        // Sidebar: devices + logout
        SizedBox(
          width: 320,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _userHeader(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Row(
                  children: [
                    const Text('Devices', style: TextStyle(fontWeight: FontWeight.bold)),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Refresh',
                      onPressed: _loadDevices,
                      icon: const Icon(Icons.refresh),
                    )
                  ],
                ),
              ),
              if (_loadingDevices) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: _devices.isEmpty
                    ? const Center(child: Text('No devices yet'))
                    : ListView.builder(
                  itemCount: _devices.length,
                  itemBuilder: (context, i) {
                    final d = _devices[i];
                    final selected = _selectedDevice?.id == d.id;
                    return ListTile(
                      selected: selected,
                      leading: const Icon(Icons.sensors),
                      title: Text(d.name),
                      subtitle: Text('${d.deviceType} • ${d.location ?? ''}'),
                      onTap: () async {
                        setState(() => _selectedDevice = d);
                        await _loadReadingsForLast7Days(d);
                      },
                    );
                  },
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.logout),
                    label: const Text('Logout'),
                    onPressed: _logout,
                  ),
                ),
              ),
            ],
          ),
        ),

        const VerticalDivider(width: 1),

        // Main: chart + chat
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: _selectedDevice == null
                ? const Center(child: Text('Select a device to view usage'))
                : SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_selectedDevice!.name, style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text('Energy (sum of readings per day) — last 7 days',
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  Card(
                    elevation: 0,
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: SizedBox(
                        height: 260,
                        child: _loadingReadings
                            ? const Center(child: CircularProgressIndicator())
                            : _buildBarChart(_dailyTotals),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // NL query box
                  Text('Ask a question', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _queryCtrl,
                          decoration: const InputDecoration(
                            hintText: 'e.g., How much energy did my devices use yesterday?',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _queryLoading ? null : _sendQuery,
                        child: _queryLoading
                            ? const SizedBox(
                            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Text('Ask'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_assistantText != null)
                    Card(
                      elevation: 0,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(_assistantText!),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _userHeader() {
    final name = _user == null
        ? ''
        : '${_user!['first_name'] ?? ''} ${_user!['last_name'] ?? ''}'.trim().isEmpty
        ? (_user!['email'] ?? '')
        : '${_user!['first_name'] ?? ''} ${_user!['last_name'] ?? ''}'.trim();
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Row(
        children: [
          CircleAvatar(
            child: Text((name.isNotEmpty ? name[0] : 'U').toUpperCase()),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  Widget _buildBarChart(Map<DateTime, double> data) {
    if (data.isEmpty) return const Center(child: Text('No data'));
    final keys = data.keys.toList()..sort();
    final formatter = DateFormat('MM/dd');

    final values = data.values.toList();
    final maxY = values.fold<double>(0.0, max).clamp(10, double.infinity);

    return BarChart(
      BarChartData(
        alignment: BarChartAlignment.spaceAround,
        maxY: maxY * 1.2,
        gridData: const FlGridData(show: true),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          leftTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: true, reservedSize: 42),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              getTitlesWidget: (value, meta) {
                final i = value.toInt();
                if (i < 0 || i >= keys.length) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 4.0),
                  child: Text(formatter.format(keys[i]), style: const TextStyle(fontSize: 10)),
                );
              },
            ),
          ),
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        ),
        barGroups: List.generate(keys.length, (i) {
          return BarChartGroupData(
            x: i,
            barRods: [
              BarChartRodData(
                toY: data[keys[i]]!,
                width: 18,
                borderRadius: BorderRadius.circular(4),
                color: Colors.indigo,
              ),
            ],
          );
        }),
      ),
    );
  }

}

// ------------ Simple models ------------
class Device {
  final String id;
  final String name;
  final String deviceType;
  final String? location;

  Device({required this.id, required this.name, required this.deviceType, this.location});

  factory Device.fromJson(Map<String, dynamic> j) {
    return Device(
      id: j['id'] as String,
      name: (j['name'] ?? '') as String,
      deviceType: (j['device_type'] ?? '') as String,
      location: (j['location'] ?? '') as String?,
    );
  }
}
