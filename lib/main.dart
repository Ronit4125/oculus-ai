import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:camera/camera.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:shake/shake.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ignore: constant_identifier_names
const String BACKEND_URL = "https://oculus-ai-backend.onrender.com";

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const OculusApp());
}

class OculusApp extends StatelessWidget {
  const OculusApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
      ),
      home: const OculusHome(),
    );
  }
}

// ─── Database Helper ──────────────────────────────────────────────────────────
class OculusDB {
  static Future<void> saveUser(String userName) async {
    try {
      await http
          .post(
            Uri.parse("$BACKEND_URL/user/save"),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({"user_name": userName}),
          )
          .timeout(const Duration(seconds: 15));
      debugPrint("✅ User saved: $userName");
    } catch (e) {
      debugPrint("⚠️ saveUser error (non-fatal): $e");
    }
  }

  static Future<String?> getEmergencyContact(String userName) async {
    try {
      final res = await http
          .get(
            Uri.parse(
              "$BACKEND_URL/user/emergency_contact?user_name=${Uri.encodeComponent(userName)}",
            ),
            headers: {"Content-Type": "application/json"},
          )
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final contact = data["emergency_contact"] as String? ?? "";
        return contact.isNotEmpty ? contact : null;
      }
    } catch (e) {
      debugPrint("⚠️ getEmergencyContact error (non-fatal): $e");
    }
    return null;
  }

  static Future<void> logNavigationStart({
    required String userName,
    required String destination,
    double lat = 0.0,
    double lng = 0.0,
  }) async {
    try {
      await http
          .post(
            Uri.parse("$BACKEND_URL/navigation/log"),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({
              "user_name": userName,
              "destination": destination,
              "arrived": false,
              "lat": lat,
              "lng": lng,
            }),
          )
          .timeout(const Duration(seconds: 15));
    } catch (e) {
      debugPrint("⚠️ logNavigationStart error (non-fatal): $e");
    }
  }

  static Future<void> logNavigationArrived({
    required String userName,
    required String destination,
    double lat = 0.0,
    double lng = 0.0,
  }) async {
    try {
      await http
          .post(
            Uri.parse("$BACKEND_URL/navigation/log"),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({
              "user_name": userName,
              "destination": destination,
              "arrived": true,
              "lat": lat,
              "lng": lng,
            }),
          )
          .timeout(const Duration(seconds: 15));
    } catch (e) {
      debugPrint("⚠️ logNavigationArrived error (non-fatal): $e");
    }
  }
}

// ─── Samantha TTS ─────────────────────────────────────────────────────────────
class Samantha {
  static FlutterTts _tts = FlutterTts();
  static bool _initialized = false;
  static String _currentTtsLang = "en-US";

  // ✅ FIXED: Replaced en-in-x-ene-local (robotic Indian kids voice) with
  //    en-us-x-sfg-local — Google's standard US English female voice.
  //    Sounds like a proper assistant. Available on all Android 5+ devices.
  //    Fallback chain if sfg is missing: tpc → tpf → iob → iom (all US English).
  //    Hindi voice kept as-is since it already sounds good.
  static const List<Map<String, String>> _englishVoiceCandidates = [
    {"name": "en-us-x-sfg-local", "locale": "en-US"},  // Google US English female (best)
    {"name": "en-us-x-tpc-local", "locale": "en-US"},  // Google US English female alt
    {"name": "en-us-x-tpf-local", "locale": "en-US"},  // Google US English female alt 2
    {"name": "en-us-x-iob-local", "locale": "en-US"},  // Google US English male
    {"name": "en-us-x-iom-local", "locale": "en-US"},  // Google US English male alt
    {"name": "en-gb-x-gbd-local", "locale": "en-GB"},  // Google UK English female fallback
  ];

  static const Map<String, String> _androidHindiVoice = {
    "name": "hi-in-x-hia-local",
    "locale": "hi-IN",
  };

  static Future<void> _init() async {
    if (_initialized) return;
    _initialized = true;
    await _configureEngine("en-US");
  }

  static Future<void> _configureEngine(String ttsLang) async {
    if (Platform.isAndroid) {
      try {
        await _tts.setEngine("com.google.android.tts");
      } catch (e) {
        debugPrint("⚠️ Google TTS engine not available: $e");
      }
    }

    try {
      await _tts.awaitSpeakCompletion(true);
    } catch (_) {}

    await _tts.setLanguage(ttsLang);
    await _applyPreferredVoice(ttsLang);
    await _tts.setSpeechRate(0.50);
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);
  }

  // ✅ FIXED: Try each English voice candidate in order until one works.
  //    This ensures we always get the best available voice on the device,
  //    even if some candidates are not installed on specific OnePlus builds.
  static Future<void> _applyPreferredVoice(String ttsLang) async {
    if (!Platform.isAndroid) return;

    if (ttsLang == "hi-IN") {
      try {
        final result = await _tts.setVoice(_androidHindiVoice);
        debugPrint("🔊 Hindi voice applied: $_androidHindiVoice ($result)");
      } catch (e) {
        debugPrint("⚠️ Hindi voice failed: $e");
      }
      return;
    }

    // Try each English candidate until one succeeds
    for (final voice in _englishVoiceCandidates) {
      try {
        await _tts.setLanguage(voice["locale"]!);
        final result = await _tts.setVoice(voice);
        // setVoice returns 1 on success on Android
        if (result == 1 || result == true) {
          debugPrint("🔊 English voice applied: ${voice['name']} ($result)");
          return;
        }
        debugPrint("⚠️ Voice ${voice['name']} returned $result, trying next...");
      } catch (e) {
        debugPrint("⚠️ Voice ${voice['name']} failed: $e, trying next...");
      }
    }
    // If all candidates fail, let Android pick its default — still better than
    // the Indian English kids chorus
    debugPrint("⚠️ All English voice candidates failed, using Android default");
  }

  // ✅ FIX: When language changes, stop current speech, recreate TTS engine,
  //    and re-apply all settings. This prevents Android from getting stuck
  //    in a mixed-language state that causes robotic/broken voice output.
  static Future<void> setLanguage(String langCode) async {
    final ttsLang = langCode == "hi" ? "hi-IN" : "en-US";
    if (_currentTtsLang == ttsLang) return;

    debugPrint("🔊 TTS language switching: $_currentTtsLang → $ttsLang");
    _currentTtsLang = ttsLang;

    try {
      await _tts.stop();
      // Recreate the engine to flush any corrupted state
      _tts = FlutterTts();
      _initialized = false;
      await _init();
      await _configureEngine(ttsLang);
      debugPrint("🔊 TTS engine recreated for $ttsLang");
    } catch (e) {
      debugPrint("⚠️ TTS setLanguage error: $e");
    }
  }

  static Future<void> speak(String text, {String language = "en"}) async {
    try {
      await _init();
      await setLanguage(language);

      // ✅ FIX: Always re-apply settings before each speak to prevent drift
      await _tts.setVolume(1.0);
      await _tts.setSpeechRate(language == "hi" ? 0.45 : 0.50);
      await _tts.setPitch(1.0);
      await _tts.stop();

      final completer = Completer<void>();
      _tts.setCompletionHandler(() {
        if (!completer.isCompleted) completer.complete();
      });
      _tts.setCancelHandler(() {
        if (!completer.isCompleted) completer.complete();
      });
      _tts.setErrorHandler((msg) {
        debugPrint("⚠️ TTS error: $msg");
        if (!completer.isCompleted) completer.complete();
      });
      await _tts.speak(text);
      await completer.future.timeout(
        const Duration(seconds: 30),
        onTimeout: () {},
      );
    } catch (e) {
      debugPrint("⚠️ Samantha.speak error: $e");
    }
  }

  static Future<void> stop() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }
}

// ─── Sequential Speak Queue ───────────────────────────────────────────────────
class SpeakQueue {
  final _queue = <_SpeakJob>[];
  bool _running = false;

  void enqueue(
    String text, {
    bool highPriority = false,
    String language = "en",
  }) {
    final job = _SpeakJob(text, language: language);
    if (highPriority) {
      _queue.insert(_queue.isEmpty ? 0 : 1, job);
    } else {
      _queue.add(job);
    }
    _drain();
  }

  Future<void> enqueueAndWait(
    String text, {
    bool highPriority = false,
    String language = "en",
  }) async {
    final job = _SpeakJob(text, language: language);
    if (highPriority) {
      _queue.insert(_queue.isEmpty ? 0 : 1, job);
    } else {
      _queue.add(job);
    }
    _drain();
    await job.done.future;
  }

  void clear() {
    for (final job in _queue) {
      if (!job.done.isCompleted) job.done.complete();
    }
    _queue.clear();
    Samantha.stop();
  }

  void _drain() async {
    if (_running) return;
    _running = true;
    while (_queue.isNotEmpty) {
      final job = _queue.removeAt(0);
      await Samantha.speak(job.text, language: job.language);
      if (!job.done.isCompleted) job.done.complete();
    }
    _running = false;
  }
}

class _SpeakJob {
  final String text;
  final String language;
  final Completer<void> done = Completer<void>();
  _SpeakJob(this.text, {this.language = "en"});
}

// ─── Navigation Engine ────────────────────────────────────────────────────────
class NavigationEngine {
  static const String _orsKey =
      "eyJvcmciOiI1YjNjZTM1OTc4NTExMTAwMDFjZjYyNDgiLCJpZCI6IjM4ZmM0Mjk0ZDZmMzQ2Zjg5NWY0OWE0YmM4MzNjYTRjIiwiaCI6Im11cm11cjY0In0=";

  String _destName = "";
  bool _isNavigating = false;
  bool get isNavigating => _isNavigating;
  String get destName => _destName;

  List<Map<String, dynamic>> _steps = [];
  int _currentStepIndex = 0;
  double? _destLat;
  double? _destLng;

  Future<Position?> getCurrentPosition() async {
    try {
      return await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      ).timeout(const Duration(seconds: 10));
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, double>?> _geocode(
    String placeName,
    Position currentPos,
  ) async {
    try {
      final encoded = Uri.encodeComponent(placeName);
      final url =
          "https://nominatim.openstreetmap.org/search?q=$encoded&format=json&limit=5";
      final res = await http
          .get(Uri.parse(url), headers: {"User-Agent": "OculusAI/1.0"})
          .timeout(const Duration(seconds: 10));

      if (res.statusCode == 200) {
        final results = jsonDecode(res.body) as List;
        if (results.isNotEmpty) {
          double bestLat = double.parse(results[0]["lat"]);
          double bestLng = double.parse(results[0]["lon"]);
          double bestDist = _distanceMeters(
            currentPos.latitude,
            currentPos.longitude,
            bestLat,
            bestLng,
          );
          for (var r in results) {
            double lat = double.parse(r["lat"]);
            double lng = double.parse(r["lon"]);
            double dist = _distanceMeters(
              currentPos.latitude,
              currentPos.longitude,
              lat,
              lng,
            );
            if (dist < bestDist) {
              bestDist = dist;
              bestLat = lat;
              bestLng = lng;
            }
          }
          return {"lat": bestLat, "lng": bestLng};
        }
      }
    } catch (e) {
      // ignore
    }
    return null;
  }

  Future<bool> setDestination(String placeName, Position currentPos) async {
    _destName = placeName;
    _steps = [];
    _currentStepIndex = 0;

    final coords = await _geocode(placeName, currentPos);
    if (coords == null) return false;

    _destLat = coords["lat"];
    _destLng = coords["lng"];

    try {
      final url =
          "https://api.openrouteservice.org/v2/directions/foot-walking/json";
      final res = await http
          .post(
            Uri.parse(url),
            headers: {
              "Authorization": _orsKey,
              "Content-Type": "application/json",
            },
            body: jsonEncode({
              "coordinates": [
                [currentPos.longitude, currentPos.latitude],
                [_destLng, _destLat],
              ],
              "instructions": true,
              "language": "en",
              "units": "m",
            }),
          )
          .timeout(const Duration(seconds: 15));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final segments = data["routes"][0]["segments"] as List;
        for (var seg in segments) {
          for (var step in seg["steps"]) {
            _steps.add({
              "instruction": step["instruction"] as String,
              "distance": (step["distance"] as num).toDouble(),
              "duration": (step["duration"] as num).toDouble(),
            });
          }
        }
        _isNavigating = true;
        return true;
      }
    } catch (e) {
      // ignore
    }
    return false;
  }

  void stopNavigation() {
    _isNavigating = false;
    _steps = [];
    _currentStepIndex = 0;
    _destLat = null;
    _destLng = null;
    _destName = "";
  }

  double _distanceMeters(double lat1, double lng1, double lat2, double lng2) {
    const R = 6371000.0;
    final dLat = _deg2rad(lat2 - lat1);
    final dLng = _deg2rad(lng2 - lng1);
    final a =
        sin(dLat / 2) * sin(dLat / 2) +
        cos(_deg2rad(lat1)) *
            cos(_deg2rad(lat2)) *
            sin(dLng / 2) *
            sin(dLng / 2);
    final c = 2 * atan2(sqrt(a), sqrt(1 - a));
    return R * c;
  }

  double _deg2rad(double deg) => deg * pi / 180;

  NavigationInstruction? getInstruction(
    Position current,
    double compassHeading,
  ) {
    if (!_isNavigating || _destLat == null || _destLng == null) return null;

    final totalDist = _distanceMeters(
      current.latitude,
      current.longitude,
      _destLat!,
      _destLng!,
    );

    if (totalDist < 15) {
      return NavigationInstruction(
        instruction: "You have arrived at $_destName",
        distanceText: "less than 15 meters",
        arrived: true,
      );
    }

    if (_steps.isEmpty) {
      return NavigationInstruction(
        instruction: "Continue towards $_destName",
        distanceText: _formatDistance(totalDist),
        arrived: false,
      );
    }

    if (_currentStepIndex < _steps.length - 1) {
      final stepDist = (_steps[_currentStepIndex]["distance"] as double);
      if (totalDist < stepDist * 0.3) _currentStepIndex++;
    }

    final step = _steps[_currentStepIndex];
    return NavigationInstruction(
      instruction: step["instruction"] as String,
      distanceText: _formatDistance(step["distance"] as double),
      arrived: false,
    );
  }

  String _formatDistance(double meters) {
    if (meters < 10) return "less than 10 meters";
    if (meters < 1000) return "${meters.round()} meters";
    return "${(meters / 1000).toStringAsFixed(1)} kilometers";
  }
}

class NavigationInstruction {
  final String instruction;
  final String distanceText;
  final bool arrived;
  NavigationInstruction({
    required this.instruction,
    required this.distanceText,
    required this.arrived,
  });
}

// ─── Home Page ────────────────────────────────────────────────────────────────
class OculusHome extends StatefulWidget {
  const OculusHome({super.key});
  @override
  State<OculusHome> createState() => _OculusHomeState();
}

class _OculusHomeState extends State<OculusHome> {
  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _loading = false;
  String _statusText = "";

  Future<void> _pingBackendUntilReady(void Function(String) onStatus) async {
    onStatus("Waking up server...");
    for (int attempt = 1; attempt <= 4; attempt++) {
      try {
        final res = await http
            .get(Uri.parse("$BACKEND_URL/health"))
            .timeout(const Duration(seconds: 20));
        if (res.statusCode == 200) {
          onStatus("Server ready ✓");
          return;
        }
      } catch (_) {}
      if (attempt < 4) {
        onStatus("Server starting... (attempt $attempt/4)");
        await Future.delayed(const Duration(seconds: 8));
      }
    }
    onStatus("Proceeding...");
  }

  Future<String> _captureUserName() async {
    const maxAttempts = 3;
    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      bool available = await _speech.initialize(
        onError: (e) {
          if (e.errorMsg != "error_speech_timeout") {
            debugPrint("STT error: $e");
          }
        },
      );
      if (!available || !mounted) break;

      if (attempt == 1) {
        await Samantha.speak(
          "Hello! I am Samantha, your visual assistant. Please say your name clearly.",
        );
      } else {
        await Samantha.speak(
          "I did not catch that. Please say your name clearly.",
        );
      }

      await Future.delayed(const Duration(milliseconds: 500));
      if (!mounted) break;

      String spokenName = "";
      final completer = Completer<void>();

      await _speech.listen(
        onResult: (result) {
          if (result.finalResult && result.recognizedWords.trim().isNotEmpty) {
            spokenName = result.recognizedWords.trim();
            if (!completer.isCompleted) completer.complete();
          }
        },
        listenFor: const Duration(seconds: 10),
        pauseFor: const Duration(seconds: 3),
        localeId: "en_IN",
        listenOptions: stt.SpeechListenOptions(cancelOnError: false),
      );

      await completer.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () {},
      );
      await _speech.stop();

      if (spokenName.isNotEmpty) {
        final name = _capitalizeName(spokenName);
        debugPrint("✅ Name captured: $name (raw: $spokenName)");
        return name;
      }
      debugPrint("⚠️ Name attempt $attempt failed");
    }
    return "Friend";
  }

  Future<void> _handleWalk() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _statusText = "Requesting permissions...";
    });

    await [
      Permission.camera,
      Permission.microphone,
      Permission.location,
    ].request();
    if (!mounted) return;

    final camStatus = await Permission.camera.status;
    final micStatus = await Permission.microphone.status;
    final locStatus = await Permission.location.status;

    if (!camStatus.isGranted) {
      setState(() {
        _loading = false;
        _statusText = "Camera permission required.";
      });
      await Samantha.speak(
        "Camera permission is required. Please enable it in your phone settings.",
      );
      await openAppSettings();
      return;
    }
    if (!micStatus.isGranted) {
      setState(() {
        _loading = false;
        _statusText = "Microphone permission required.";
      });
      await Samantha.speak(
        "Microphone permission is required. Please enable it in your phone settings.",
      );
      await openAppSettings();
      return;
    }
    if (!locStatus.isGranted) {
      await Samantha.speak(
        "Location permission denied. Navigation features will not work.",
      );
    }

    await _pingBackendUntilReady((msg) {
      if (mounted) setState(() => _statusText = msg);
    });
    if (!mounted) return;

    setState(() => _statusText = "Listening for your name...");
    final userName = await _captureUserName();
    if (!mounted) return;

    setState(() => _statusText = "Welcome, $userName!");
    OculusDB.saveUser(userName);

    await Samantha.speak(
      "Hello $userName! Initializing your environment scanner. Please wait.",
    );
    if (!mounted) return;

    final cams = await availableCameras();
    if (cams.isNotEmpty && mounted) {
      setState(() => _loading = false);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => VisionPage(camera: cams[0], userName: userName),
        ),
      );
    } else {
      setState(() {
        _loading = false;
        _statusText = "Camera not available.";
      });
    }
  }

  String _capitalizeName(String name) {
    if (name.isEmpty) return name;
    String firstName = name.split(' ').first;
    firstName = firstName.replaceAll(RegExp(r'[^a-zA-Z]'), '');
    if (firstName.isEmpty) return "Friend";
    return firstName[0].toUpperCase() + firstName.substring(1).toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          Positioned(
            top: 52,
            left: 20,
            child: Container(
              width: 56,
              height: 56,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
              ),
              child: ClipOval(
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Image.asset(
                    'assets/images/logo.jpeg',
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  "OCULUS AI",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 40,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 5,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  "Visual Assistant",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.white54,
                    letterSpacing: 3,
                  ),
                ),
                if (_statusText.isNotEmpty) ...[
                  const SizedBox(height: 30),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 40),
                    child: Text(
                      _statusText,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 16,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 60),
              child: _loading
                  ? const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(color: Colors.white),
                        SizedBox(height: 16),
                        Text(
                          "Please wait...",
                          style: TextStyle(color: Colors.white54, fontSize: 13),
                        ),
                      ],
                    )
                  : ElevatedButton(
                      onPressed: _handleWalk,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 60,
                          vertical: 20,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      child: const Text(
                        "WALK",
                        style: TextStyle(
                          color: Colors.black,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 3,
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Vision Page ──────────────────────────────────────────────────────────────
class VisionPage extends StatefulWidget {
  final CameraDescription camera;
  final String userName;
  const VisionPage({super.key, required this.camera, required this.userName});
  @override
  State<VisionPage> createState() => _VisionPageState();
}

class _VisionPageState extends State<VisionPage> {
  late CameraController _controller;
  final stt.SpeechToText _speech = stt.SpeechToText();
  final NavigationEngine _navEngine = NavigationEngine();
  final SpeakQueue _speakQueue = SpeakQueue();

  String _status = "Initializing...";
  bool _isBusy = false;
  bool _cameraReady = false;
  bool _isListening = false;
  bool _isScanInFlight = false;
  bool _navScanLoopRunning = false;
  double _compassHeading = 0;

  String _currentLanguage = "en";

  // ─── SOS ─────────────────────────────────────────────────────────────────
  String? _emergencyContact;
  bool _sosArmed = true;
  bool _sosBusy = false;
  ShakeDetector? _shakeDetector;
  bool _backendWarmedUp = false;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _initCamera();
    _initCompass();
    _initSOS();
  }

  Future<void> _warmUpBackend() async {
    if (_backendWarmedUp) return;
    debugPrint("🔥 Warming up backend...");
    try {
      final res = await http
          .get(Uri.parse("$BACKEND_URL/health"))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode == 200) {
        _backendWarmedUp = true;
        debugPrint("✅ Backend warmed up");
      }
    } catch (e) {
      debugPrint("⚠️ Backend warm-up failed (non-fatal): $e");
    }
  }

  Future<void> _initSOS() async {
    final prefs = await SharedPreferences.getInstance();
    final cachedName = prefs.getString('user_name') ?? '';
    final cachedContact = prefs.getString('emergency_contact') ?? '';

    if (cachedName == widget.userName && cachedContact.isNotEmpty) {
      _emergencyContact = cachedContact;
      debugPrint("✅ Emergency contact loaded from cache: $cachedContact");
    } else {
      debugPrint(
        "🔍 Checking MongoDB for emergency contact: ${widget.userName}",
      );
      final dbContact = await OculusDB.getEmergencyContact(widget.userName);
      if (dbContact != null && dbContact.isNotEmpty) {
        _emergencyContact = dbContact;
        await prefs.setString('user_name', widget.userName);
        await prefs.setString('emergency_contact', dbContact);
        debugPrint("✅ Emergency contact loaded from MongoDB: $dbContact");
      } else {
        _emergencyContact = null;
        await prefs.setString('user_name', widget.userName);
        await prefs.remove('emergency_contact');
        debugPrint("🆕 New user: ${widget.userName}, will prompt for contact");
      }
    }

    _shakeDetector = ShakeDetector.autoStart(
      onPhoneShake: (_) => _onShakeDetected(),
      minimumShakeCount: 3,
      shakeSlopTimeMS: 500,
      shakeCountResetTime: 3000,
      shakeThresholdGravity: 2.7,
    );
  }

  void _onShakeDetected() {
    if (!_sosArmed || _sosBusy || !mounted) return;
    debugPrint("📳 Shake SOS triggered");
    _triggerSOS();
  }

  Future<void> _promptEmergencyContactIfNeeded() async {
    if (_emergencyContact != null && _emergencyContact!.isNotEmpty) return;

    await _speakQueue.enqueueAndWait(
      "For your safety, I need to save an emergency contact. "
      "Please say your contact's phone number, digit by digit, "
      "including the country code. For example: plus 9 1 9 8 7 6 5 4 3 2 1 0. "
      "Say skip if you want to set this up later.",
    );

    String? confirmedNumber;
    int attempts = 0;
    const maxAttempts = 3;

    while (attempts < maxAttempts && confirmedNumber == null) {
      attempts++;
      if (!mounted) return;

      final spokenRaw = await _listenOnce(listenSeconds: 12, pauseSeconds: 4);
      if (!mounted) return;

      if (spokenRaw.isEmpty) {
        if (attempts < maxAttempts) {
          await _speakQueue.enqueueAndWait(
            "I did not hear anything. Please say the number again.",
          );
        }
        continue;
      }

      if (spokenRaw.contains("skip") || spokenRaw.contains("later")) {
        await _speakQueue.enqueueAndWait(
          "No problem. You can set the emergency contact later by saying set emergency contact at any time.",
        );
        return;
      }

      final phoneNumber = _spokenToPhoneNumber(spokenRaw);
      if (phoneNumber.length < 7) {
        if (attempts < maxAttempts) {
          await _speakQueue.enqueueAndWait(
            "That number seems too short. Please say the full number with country code, digit by digit.",
          );
        }
        continue;
      }

      final readableNumber = phoneNumber.split('').join(' ');
      await _speakQueue.enqueueAndWait(
        "I heard: $readableNumber. Say confirm to save this number, or retry to say it again, or skip to skip.",
      );

      if (!mounted) return;
      final confirmation = await _listenOnce(listenSeconds: 6, pauseSeconds: 2);
      if (!mounted) return;

      if (confirmation.contains("confirm") || confirmation.contains("yes")) {
        confirmedNumber = phoneNumber;
      } else if (confirmation.contains("skip") ||
          confirmation.contains("later")) {
        await _speakQueue.enqueueAndWait(
          "No problem. You can set the emergency contact later.",
        );
        return;
      } else {
        if (attempts < maxAttempts) {
          await _speakQueue.enqueueAndWait(
            "Okay, let's try again. Please say the full phone number with country code, digit by digit.",
          );
        }
      }
    }

    if (confirmedNumber != null) {
      await _saveEmergencyContact(confirmedNumber);
    } else {
      await _speakQueue.enqueueAndWait(
        "I was unable to capture the number. You can set the emergency contact later by saying set emergency contact.",
      );
    }
  }

  Future<String> _listenOnce({
    int listenSeconds = 8,
    int pauseSeconds = 3,
  }) async {
    try {
      bool available = await _speech.initialize(
        onError: (e) {
          if (e.errorMsg != "error_speech_timeout") {
            debugPrint("STT listenOnce error: ${e.errorMsg}");
          }
        },
      );
      if (!available) return "";

      String heard = "";
      final completer = Completer<void>();

      await _speech.listen(
        onResult: (result) {
          if (result.recognizedWords.trim().isNotEmpty) {
            heard = result.recognizedWords.toLowerCase().trim();
            if (result.finalResult && !completer.isCompleted) {
              completer.complete();
            }
          }
        },
        listenFor: Duration(seconds: listenSeconds),
        pauseFor: Duration(seconds: pauseSeconds),
        localeId: "en_IN",
        listenOptions: stt.SpeechListenOptions(cancelOnError: false),
      );

      await completer.future.timeout(
        Duration(seconds: listenSeconds + 2),
        onTimeout: () {},
      );
      await _speech.stop();
      return heard;
    } catch (e) {
      debugPrint("⚠️ _listenOnce error: $e");
      return "";
    }
  }

  String _spokenToPhoneNumber(String spoken) {
    final wordToDigit = <String, String>{
      'zero': '0',
      'one': '1',
      'two': '2',
      'three': '3',
      'four': '4',
      'five': '5',
      'six': '6',
      'seven': '7',
      'eight': '8',
      'nine': '9',
      'oh': '0',
      'to': '2',
      'for': '4',
      'ate': '8',
      'won': '1',
      'tree': '3',
      'nein': '9',
      'fife': '5',
    };
    final clean = spoken
        .toLowerCase()
        .replaceAll(RegExp(r'[^\w\s+]'), ' ')
        .trim();
    final tokens = clean.split(RegExp(r'\s+'));
    final buffer = StringBuffer();
    bool firstToken = true;
    for (final token in tokens) {
      if (firstToken && (token == 'plus' || token == '+')) {
        buffer.write('+');
        firstToken = false;
        continue;
      }
      firstToken = false;
      if (wordToDigit.containsKey(token)) {
        buffer.write(wordToDigit[token]);
      } else if (RegExp(r'^\d+$').hasMatch(token)) {
        buffer.write(token);
      }
    }
    return buffer.toString();
  }

  Future<void> _saveEmergencyContact(String number) async {
    _emergencyContact = number;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('emergency_contact', number);
    await prefs.setString('user_name', widget.userName);
    try {
      await http
          .post(
            Uri.parse("$BACKEND_URL/user/emergency_contact"),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({
              "user_name": widget.userName,
              "emergency_contact": number,
            }),
          )
          .timeout(const Duration(seconds: 15));
      debugPrint("✅ Emergency contact saved to MongoDB: $number");
    } catch (e) {
      debugPrint("⚠️ Could not save emergency contact to server: $e");
    }
    _speakQueue.enqueue(
      "Emergency contact saved. I will message them if you trigger S O S.",
    );
  }

  Future<void> _voiceSetEmergencyContact() async {
    _speakQueue.clear();
    await _speakQueue.enqueueAndWait(
      "Please say your emergency contact's phone number digit by digit, including the country code.",
    );

    final spokenRaw = await _listenOnce(listenSeconds: 12, pauseSeconds: 4);
    if (!mounted) return;

    if (spokenRaw.isEmpty || spokenRaw.contains("skip")) {
      _speakQueue.enqueue("Emergency contact update cancelled.");
      return;
    }

    final phoneNumber = _spokenToPhoneNumber(spokenRaw);
    if (phoneNumber.length < 7) {
      _speakQueue.enqueue(
        "That number seems too short. Please try again by saying set emergency contact.",
      );
      return;
    }

    final readableNumber = phoneNumber.split('').join(' ');
    await _speakQueue.enqueueAndWait(
      "I heard: $readableNumber. Say confirm to save, or cancel.",
    );

    final confirmation = await _listenOnce(listenSeconds: 6, pauseSeconds: 2);
    if (!mounted) return;

    if (confirmation.contains("confirm") || confirmation.contains("yes")) {
      await _saveEmergencyContact(phoneNumber);
    } else {
      _speakQueue.enqueue("Emergency contact update cancelled.");
    }
  }

  Future<void> _triggerSOS() async {
    if (_sosBusy || !mounted) return;
    _sosBusy = true;
    _sosArmed = false;

    if (mounted) setState(() => _status = "🆘 SOS triggered! Sending help...");
    _speakQueue.clear();
    _speakQueue.enqueue(
      "SOS detected. Sending emergency message. Please stay calm.",
      highPriority: true,
    );

    Position? pos = await _navEngine.getCurrentPosition();
    final double lat = pos?.latitude ?? 0.0;
    final double lng = pos?.longitude ?? 0.0;

    String photoBase64 = "";
    try {
      if (_cameraReady) {
        final image = await _takePictureNoFlash();
        final bytes = await image.readAsBytes();
        photoBase64 = base64Encode(bytes);
      }
    } catch (e) {
      debugPrint("⚠️ SOS photo capture failed: $e");
    }

    bool sosSent = false;
    try {
      final res = await http
          .post(
            Uri.parse("$BACKEND_URL/sos"),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({
              "user_name": widget.userName,
              "lat": lat,
              "lng": lng,
              "image": photoBase64,
              "emergency_contact": _emergencyContact ?? "",
            }),
          )
          .timeout(const Duration(seconds: 40));
      sosSent = res.statusCode == 200;
    } catch (e) {
      debugPrint("⚠️ SOS POST error: $e");
    }

    if (sosSent) {
      _speakQueue.enqueue(
        "SOS sent to your emergency contact. Help is on the way.",
        highPriority: true,
      );
      if (mounted) setState(() => _status = "✅ SOS sent.");
    } else {
      _speakQueue.enqueue(
        "SOS message could not be sent. Please call for help directly.",
        highPriority: true,
      );
      if (mounted) setState(() => _status = "⚠️ SOS failed.");
    }

    _sosBusy = false;
    Future.delayed(const Duration(seconds: 30), () {
      if (mounted) {
        _sosArmed = true;
        debugPrint("✅ SOS re-armed");
      }
    });
  }

  void _initCompass() {
    FlutterCompass.events?.listen((event) {
      if (event.heading != null && mounted) {
        setState(() => _compassHeading = event.heading!);
      }
    });
  }

  Future<void> _forceFlashOff() async {
    try {
      if (_controller.value.isInitialized) {
        await _controller.setFlashMode(FlashMode.off);
      }
    } catch (e) {
      debugPrint("⚠️ Could not force camera flash off: $e");
    }
  }

  Future<XFile> _takePictureNoFlash() async {
    await _forceFlashOff();
    final image = await _controller.takePicture();
    await _forceFlashOff();
    return image;
  }

  Future<void> _initCamera() async {
    _controller = CameraController(
      widget.camera,
      ResolutionPreset.high,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );
    await _controller.initialize();
    if (!mounted) return;

    await _forceFlashOff();
    await _controller.setExposureMode(ExposureMode.auto);
    await _controller.setFocusMode(FocusMode.auto);
    await _forceFlashOff();

    setState(() {
      _cameraReady = true;
      _status = "Ready. Scanning environment...";
    });

    await _speakQueue.enqueueAndWait(
      "System ready, ${widget.userName}. I am scanning your environment. "
      "Say take me to, followed by any place name, for navigation. "
      "Aap Hindi mein bhi bol sakte hain.",
    );

    await _warmUpBackend();
    await _promptEmergencyContactIfNeeded();
    await Future.delayed(const Duration(seconds: 2));

    _autoScan();
    _startVoiceCommandLoop();
  }

  Future<void> _startNavigation(String destination) async {
    if (destination.isEmpty) return;
    setState(() => _status = "Finding $destination...");

    final isHindi = _currentLanguage == "hi";
    await _speakQueue.enqueueAndWait(
      isHindi
          ? "$destination dhundh rahi hoon. Thoda ruko."
          : "Looking for $destination near you. Please wait.",
      language: _currentLanguage,
    );

    Position? pos = await _navEngine.getCurrentPosition();
    if (pos == null) {
      await _speakQueue.enqueueAndWait(
        isHindi
            ? "Location nahi mili. GPS check karo."
            : "Sorry, I could not get your location. Please check GPS.",
        language: _currentLanguage,
      );
      return;
    }

    bool found = await _navEngine.setDestination(destination, pos);
    if (!found) {
      await _speakQueue.enqueueAndWait(
        isHindi
            ? "$destination nahi mila. Koi aur naam try karo."
            : "Sorry, I could not find $destination nearby. Please try a different name.",
        language: _currentLanguage,
      );
      return;
    }

    OculusDB.logNavigationStart(
      userName: widget.userName,
      destination: destination,
      lat: pos.latitude,
      lng: pos.longitude,
    );

    if (!_navScanLoopRunning) _navScanLoop();
  }

  Future<void> _navScanLoop() async {
    if (_navScanLoopRunning) return;
    _navScanLoopRunning = true;
    debugPrint("🔁 navScanLoop started");
    await Future.delayed(const Duration(seconds: 3));

    while (mounted && _navEngine.isNavigating) {
      try {
        if (_cameraReady && !_isScanInFlight && !_isListening) {
          _isScanInFlight = true;

          Position? pos = await _navEngine.getCurrentPosition();
          String navInstruction = "continue towards ${_navEngine.destName}";
          String distanceText = "";

          if (pos != null) {
            final instruction = _navEngine.getInstruction(pos, _compassHeading);
            if (instruction != null) {
              if (instruction.arrived) {
                OculusDB.logNavigationArrived(
                  userName: widget.userName,
                  destination: _navEngine.destName,
                  lat: pos.latitude,
                  lng: pos.longitude,
                );
                _navEngine.stopNavigation();
                _speakQueue.clear();
                _speakQueue.enqueue(
                  "You have arrived at your destination. Navigation complete.",
                  highPriority: true,
                );
                if (mounted) setState(() => _status = "Arrived!");
                _isScanInFlight = false;
                break;
              }
              navInstruction = instruction.instruction;
              distanceText = instruction.distanceText;
            }
          }

          final image = await _takePictureNoFlash();
          final bytes = await image.readAsBytes();

          final isHindi = _currentLanguage == "hi";
          final navQuery = isHindi
              ? "nav_scan|${_navEngine.destName}|$navInstruction|$distanceText|hi"
              : "nav_scan|${_navEngine.destName}|$navInstruction|$distanceText|en";

          final res = await http
              .post(
                Uri.parse("$BACKEND_URL/analyze"),
                headers: {"Content-Type": "application/json"},
                body: jsonEncode({
                  "image": base64Encode(bytes),
                  "user_query": navQuery,
                  "user_name": widget.userName,
                }),
              )
              .timeout(const Duration(seconds: 90));

          if (res.statusCode == 200 && mounted && _navEngine.isNavigating) {
            final respBody = jsonDecode(res.body);
            final combined = respBody["response"] ?? "";
            final lang = respBody["language"] ?? "en";
            if (combined.isNotEmpty) {
              if (mounted) {
                setState(() {
                  _currentLanguage = lang;
                  _status = combined;
                });
              }
              _speakQueue.enqueue(combined, language: lang);
            }
          } else if ((res.statusCode == 429 || res.statusCode == 503) &&
              mounted &&
              _navEngine.isNavigating) {
            _speakQueue.enqueue(
              "AI service is temporarily unavailable. Keep walking, I will retry shortly.",
            );
          }
          _isScanInFlight = false;
        }
      } on TimeoutException {
        _isScanInFlight = false;
        if (mounted && _navEngine.isNavigating) {
          _speakQueue.enqueue(
            "Connection slow. Please keep walking. I will update you shortly.",
          );
        }
      } on SocketException catch (e) {
        _isScanInFlight = false;
        debugPrint("🔁 navScanLoop SocketException: $e");
        if (mounted && _navEngine.isNavigating) {
          _speakQueue.enqueue(
            "Network error. Please check your connection. Keep walking.",
          );
        }
      } catch (e) {
        _isScanInFlight = false;
        debugPrint("🔁 navScanLoop ERROR: $e");
        if (mounted && _navEngine.isNavigating) {
          _speakQueue.enqueue("Connection issue. I will retry shortly.");
        }
      }
      await Future.delayed(const Duration(seconds: 8));
    }

    _navScanLoopRunning = false;
    debugPrint("🔁 navScanLoop ended");
  }

  void _stopNavigation() {
    _speakQueue.clear();
    _navEngine.stopNavigation();
    _navScanLoopRunning = false;
    _isScanInFlight = false;
    _speakQueue.enqueue("Navigation stopped. Resuming environment scanning.");
    if (mounted) setState(() => _status = "Ready. Scanning environment...");
  }

  void _startVoiceCommandLoop() async {
    await Future.delayed(const Duration(seconds: 3));
    while (mounted) {
      bool heardCommand = false;
      try {
        if (!_isListening && mounted) {
          heardCommand = await _listenForCommand();
        }
      } catch (e) {
        debugPrint("⚠️ Voice command loop error (non-fatal): $e");
        try {
          await _speech.stop();
        } catch (_) {}
        if (mounted) setState(() => _isListening = false);
      }
      await Future.delayed(Duration(seconds: heardCommand ? 1 : 3));
    }
  }

  String _extractHindiDestination(String heard) {
    const stripPhrases = [
      "leke chalo",
      "leke chlo",
      "leke chale",
      "le ke chalo",
      "le ke chlo",
      "le chalo",
      "le chlo",
      "le ja",
      "leja",
      "le jao",
      "jana hai",
      "jana he",
      "jana h",
      "chalna hai",
      "chalna he",
      "chalte hain",
      "chalo mujhe",
      "mujhe le",
      "mujhko le",
      "mujhko leke",
      "le ke jao",
      "le ke jana",
      "mujhko",
      "mujhe",
      "please",
      "zara",
      "bhai",
      "take me to",
      "navigate to",
      "go to",
      "find",
    ];
    String dest = heard.toLowerCase();
    for (final phrase in stripPhrases) {
      dest = dest.replaceAll(phrase, "");
    }
    dest = dest.replaceAll(RegExp(r'\s+'), ' ').trim();
    return dest;
  }

  Future<bool> _listenForCommand() async {
    if (!mounted || _isListening) return false;

    bool available = await _speech.initialize(
      onError: (error) {
        if (error.errorMsg != "error_speech_timeout") {
          debugPrint("STT command error: ${error.errorMsg}");
        }
        if (mounted) setState(() => _isListening = false);
      },
    );
    if (!available || !mounted) return false;

    setState(() => _isListening = true);
    String heard = "";

    try {
      final completer = Completer<void>();

      await _speech.listen(
        onResult: (result) {
          if (result.recognizedWords.trim().isNotEmpty) {
            heard = result.recognizedWords.toLowerCase().trim();
          }
          if (result.finalResult && !completer.isCompleted) {
            completer.complete();
          }
        },
        listenFor: const Duration(seconds: 12),
        pauseFor: const Duration(seconds: 4),
        localeId: "en_IN",
        listenOptions: stt.SpeechListenOptions(cancelOnError: false),
      );

      await completer.future.timeout(
        const Duration(seconds: 14),
        onTimeout: () {},
      );
      await _speech.stop();
    } catch (e) {
      debugPrint("⚠️ _listenForCommand STT error: $e");
      await _speech.stop();
    }

    if (!mounted) return false;
    setState(() => _isListening = false);
    if (heard.isEmpty) return false;

    debugPrint("🎤 Heard: $heard");

    // ── HINDI NAVIGATION ──────────────────────────────────────────────────
    final hindiNavTriggers = [
      "leke chalo",
      "leke chlo",
      "leke chale",
      "le ke chalo",
      "le ke chlo",
      "le chalo",
      "le chlo",
      "le ja",
      "leja",
      "le jao",
      "jana hai",
      "jana he",
      "jana h",
      "chalna hai",
      "chalna he",
      "chalo mujhe",
      "mujhe le",
      "mujhko le",
      "mujhko leke",
      "le ke jao",
    ];
    final isHindiNav = hindiNavTriggers.any((t) => heard.contains(t));

    if (isHindiNav) {
      final destination = _extractHindiDestination(heard);
      debugPrint("🧭 Hindi nav destination: '$destination'");
      if (destination.isNotEmpty) {
        _currentLanguage = "hi";
        await _startNavigation(destination);
      } else {
        _speakQueue.enqueue(
          "Destination samajh nahi aayi. Please dobara bolein, jaise: manav rachna le chalo.",
          language: "hi",
        );
      }
      return true;
    }

    // ── HINDI SCAN ────────────────────────────────────────────────────────
    if (heard.contains("kya hai") ||
        heard.contains("batao") ||
        heard.contains("aage kya") ||
        heard.contains("scene batao") ||
        heard.contains("dekho") ||
        heard.contains("kya dikh")) {
      _currentLanguage = "hi";
      await _forceScan(
        "Aage kya hai? Koi bhi khatara ho toh batao. Hindi mein jawab do.",
      );
      return true;
    }

    // ── HINDI STOP ────────────────────────────────────────────────────────
    if (heard.contains("band karo") ||
        heard.contains("navigation band") ||
        heard.contains("ruk jao") ||
        heard.contains("rukao") ||
        heard.contains("roko")) {
      _stopNavigation();
      return true;
    }

    // ── HINDI LOCATION ────────────────────────────────────────────────────
    if (heard.contains("kahan hun") ||
        heard.contains("meri location") ||
        heard.contains("main kahan")) {
      _currentLanguage = "hi";
      await _speakCurrentLocation();
      return true;
    }

    // ── ENGLISH NAVIGATION ────────────────────────────────────────────────
    if (heard.contains("take me to") ||
        heard.contains("navigate to") ||
        heard.contains("go to")) {
      final rawDest = heard
          .replaceAll("take me to", "")
          .replaceAll("navigate to", "")
          .replaceAll("go to", "")
          .trim();
      if (rawDest.isNotEmpty) {
        _currentLanguage = "en";
        final nearbyObjects = [
          "door",
          "stairs",
          "staircase",
          "lift",
          "elevator",
          "exit",
          "entrance",
          "table",
          "chair",
          "wall",
          "window",
        ];
        final isNearbyObject = nearbyObjects.any(
          (w) => rawDest == w || rawDest == "the $w",
        );
        if (isNearbyObject) {
          await _forceScan(
            "Guide me to the $rawDest. Tell me exactly where it is and how to reach it.",
          );
        } else {
          await _startNavigation(rawDest);
        }
      } else {
        _speakQueue.enqueue("Please say the destination after take me to.");
      }
      return true;
    }

    // ── ENGLISH STOP ──────────────────────────────────────────────────────
    if (heard.contains("stop navigation") || heard.contains("stop guiding")) {
      _stopNavigation();
      return true;
    }

    // ── ENGLISH SCAN ──────────────────────────────────────────────────────
    if (heard.contains("scan") ||
        heard.contains("what do you see") ||
        heard.contains("describe") ||
        heard.contains("analyse") ||
        heard.contains("analyze") ||
        heard.contains("what is in front") ||
        heard.contains("what's in front") ||
        heard.contains("what is ahead") ||
        heard.contains("what's ahead")) {
      _currentLanguage = "en";
      await _forceScan("Describe the scene and any hazards in detail.");
      return true;
    }

    // ── LOCATION ──────────────────────────────────────────────────────────
    if (heard.contains("where am i") || heard.contains("my location")) {
      await _speakCurrentLocation();
      return true;
    }

    // ── SOS ───────────────────────────────────────────────────────────────
    if (heard.contains("sos") ||
        heard.contains("help me") ||
        heard.contains("emergency") ||
        heard.contains("madad")) {
      await _triggerSOS();
      return true;
    }

    // ── EMERGENCY CONTACT ─────────────────────────────────────────────────
    if (heard.contains("set emergency contact") ||
        heard.contains("change emergency contact") ||
        heard.contains("update emergency contact")) {
      await _voiceSetEmergencyContact();
      return true;
    }

    return true;
  }

  Future<void> _speakCurrentLocation() async {
    setState(() => _isBusy = true);
    _speakQueue.enqueue("Getting your location.");
    Position? pos = await _navEngine.getCurrentPosition();
    if (pos != null) {
      _speakQueue.enqueue(
        "You are at latitude ${pos.latitude.toStringAsFixed(4)}, "
        "longitude ${pos.longitude.toStringAsFixed(4)}. "
        "Accuracy is ${pos.accuracy.toStringAsFixed(0)} meters.",
      );
    } else {
      _speakQueue.enqueue("Sorry, I could not get your location right now.");
    }
    if (mounted) setState(() => _isBusy = false);
  }

  Future<void> _analyze(String query) async {
    if (!mounted || _isBusy || !_cameraReady || _isScanInFlight) return;
    _isScanInFlight = true;
    if (mounted) {
      setState(() {
        _isBusy = true;
        _status = "Analyzing environment...";
      });
    }

    try {
      int attempts = 0;
      const maxAttempts = 2;

      while (attempts < maxAttempts) {
        attempts++;
        try {
          final image = await _takePictureNoFlash();
          final bytes = await image.readAsBytes();

          final res = await http
              .post(
                Uri.parse("$BACKEND_URL/analyze"),
                headers: {"Content-Type": "application/json"},
                body: jsonEncode({
                  "image": base64Encode(bytes),
                  "user_query": query,
                  "user_name": widget.userName,
                }),
              )
              .timeout(const Duration(seconds: 90));

          if (res.statusCode == 200 && mounted) {
            final respBody = jsonDecode(res.body);
            final reply = respBody["response"] ?? "No response received.";
            final lang = respBody["language"] ?? "en";
            if (mounted) {
              setState(() {
                _currentLanguage = lang;
                _status = reply;
              });
            }
            _speakQueue.enqueue(reply, language: lang);
            return;
          } else if (res.statusCode == 429 || res.statusCode == 503) {
            if (mounted) {
              setState(() => _status = "AI service limit reached.");
              _speakQueue.enqueue(
                "AI service is temporarily unavailable. Please try again in a few minutes.",
              );
            }
            return;
          } else {
            debugPrint(
              "⚠️ _analyze backend ${res.statusCode} attempt $attempts",
            );
            if (attempts >= maxAttempts && mounted) {
              setState(() => _status = "Scan error. Retrying soon...");
              _speakQueue.enqueue(
                "I had trouble scanning. Will try again shortly.",
              );
            }
          }
        } on TimeoutException {
          debugPrint("⚠️ _analyze timeout attempt $attempts");
          if (attempts >= maxAttempts && mounted) {
            setState(() => _status = "Connection timeout. Retrying soon...");
            _speakQueue.enqueue(
              "Server is taking longer than usual. I will try again shortly.",
            );
          } else {
            await Future.delayed(const Duration(seconds: 5));
          }
        } on SocketException catch (e) {
          debugPrint("⚠️ _analyze SocketException: $e");
          if (attempts >= maxAttempts && mounted) {
            setState(() => _status = "No connection. Retrying soon...");
            _speakQueue.enqueue(
              "I could not connect to the server. Please check your Wi-Fi.",
            );
          } else {
            await Future.delayed(const Duration(seconds: 5));
          }
        } catch (e) {
          debugPrint("⚠️ _analyze error: $e");
          if (attempts >= maxAttempts && mounted) {
            setState(() => _status = "Connection error. Retrying soon...");
            _speakQueue.enqueue("Connection error. I will retry shortly.");
          } else {
            await Future.delayed(const Duration(seconds: 5));
          }
        }
      }
    } finally {
      _isScanInFlight = false;
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _forceScan(String query) async {
    if (!mounted || !_cameraReady) return;
    _isScanInFlight = true;

    try {
      if (mounted) setState(() => _status = "Analyzing environment...");
      final image = await _takePictureNoFlash();
      final bytes = await image.readAsBytes();

      final res = await http
          .post(
            Uri.parse("$BACKEND_URL/analyze"),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({
              "image": base64Encode(bytes),
              "user_query": query,
              "user_name": widget.userName,
            }),
          )
          .timeout(const Duration(seconds: 90));

      if (res.statusCode == 200 && mounted) {
        final respBody = jsonDecode(res.body);
        final scanReply = respBody["response"] ?? "No response received.";
        final lang = respBody["language"] ?? "en";

        if (mounted) setState(() => _currentLanguage = lang);

        String finalReply = scanReply;
        if (_navEngine.isNavigating) {
          Position? pos = await _navEngine.getCurrentPosition();
          if (pos != null) {
            final instruction = _navEngine.getInstruction(pos, _compassHeading);
            if (instruction != null && !instruction.arrived) {
              finalReply =
                  "${instruction.instruction}, ${instruction.distanceText}. $scanReply";
            }
          }
        }

        if (mounted) setState(() => _status = finalReply);
        _speakQueue.clear();
        _speakQueue.enqueue(finalReply, highPriority: true, language: lang);
      } else if (res.statusCode == 429 || res.statusCode == 503) {
        _speakQueue.enqueue(
          "AI service is temporarily unavailable. Please try again in a few minutes.",
        );
      } else {
        _speakQueue.enqueue(
          "Sorry, I could not analyze the environment right now.",
        );
      }
    } on TimeoutException {
      _speakQueue.enqueue(
        "The server is warming up. Please wait a moment and try again.",
      );
      debugPrint("⚠️ _forceScan timeout");
    } on SocketException catch (e) {
      _speakQueue.enqueue("No internet connection. Please check your Wi-Fi.");
      debugPrint("⚠️ _forceScan SocketException: $e");
    } catch (e) {
      _speakQueue.enqueue(
        "Sorry, I could not analyze the environment right now.",
      );
      debugPrint("⚠️ _forceScan error: $e");
    } finally {
      _isScanInFlight = false;
    }
  }

  void _autoScan() async {
    await Future.delayed(const Duration(seconds: 20));
    while (mounted) {
      if (mounted &&
          !_isListening &&
          !_navEngine.isNavigating &&
          !_isScanInFlight) {
        final query = _currentLanguage == "hi"
            ? "Aage kya hai? Koi bhi khatara ho toh batao. Hindi mein jawab do."
            : "Describe the scene and any hazards.";
        await _analyze(query);
      }
      await Future.delayed(const Duration(seconds: 15));
    }
  }

  @override
  void dispose() {
    _shakeDetector?.stopListening();
    _speakQueue.clear();
    _controller.dispose();
    _speech.stop();
    Samantha.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            if (_cameraReady)
              Positioned.fill(
                child: FittedBox(
                  fit: BoxFit.cover,
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: _controller.value.previewSize?.height ?? 1,
                    height: _controller.value.previewSize?.width ?? 1,
                    child: CameraPreview(_controller),
                  ),
                ),
              )
            else
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),

            if (_navEngine.isNavigating)
              Positioned(
                top: 50,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.blue.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.navigation,
                          color: Colors.white,
                          size: 16,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          "Navigating to ${_navEngine.destName}",
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            if (_isListening)
              Positioned(
                top: _navEngine.isNavigating ? 100 : 50,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.mic, color: Colors.white, size: 16),
                        const SizedBox(width: 8),
                        Text(
                          _currentLanguage == "hi"
                              ? "सुन रही हूँ..."
                              : "Listening...",
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            Positioned(
              top: 52,
              left: 20,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: _currentLanguage == "hi"
                      ? Colors.orange.withValues(alpha: 0.85)
                      : Colors.white.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _currentLanguage == "hi" ? "हिंदी" : "EN",
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),

            Positioned(
              top: 52,
              right: 20,
              child: GestureDetector(
                onLongPress: () {
                  if (_sosArmed && !_sosBusy) _triggerSOS();
                },
                child: Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _sosArmed
                        ? Colors.red.withValues(alpha: 0.85)
                        : Colors.grey.withValues(alpha: 0.5),
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: const Center(
                    child: Text(
                      "SOS",
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                width: double.infinity,
                color: Colors.black87,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 20,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_isBusy)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: LinearProgressIndicator(color: Colors.white),
                      ),
                    Text(
                      _status,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}