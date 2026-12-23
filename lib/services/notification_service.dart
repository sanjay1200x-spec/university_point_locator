import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();

  Function(Map<String, dynamic>)? _onNotificationOpened;

  /// A tap that COLD-STARTED the app fires its one-shot post-frame dispatch
  /// before map_screen (which mounts several frames later) has registered -
  /// the payload used to be dropped into the void. Buffered here and replayed
  /// to the FIRST registrant instead.
  Map<String, dynamic>? _pendingLaunchPayload;

  Function(Map<String, dynamic>)? get onNotificationOpened =>
      _onNotificationOpened;

  set onNotificationOpened(Function(Map<String, dynamic>)? callback) {
    _onNotificationOpened = callback;
    final pending = _pendingLaunchPayload;
    if (callback != null && pending != null) {
      _pendingLaunchPayload = null;
      // Next frame: screens assign the callback during build/initState and
      // set up their own navigation in post-frame callbacks.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Only if still registered - the screen may have been disposed.
        if (identical(_onNotificationOpened, callback)) {
          callback(pending);
        }
      });
    }
  }

  /// True only after [initialize] succeeded on a platform that can actually
  /// deliver notifications. [ensurePermission] consults this so a toggle never
  /// claims an alert is armed on web/desktop or when init failed.
  bool _initialized = false;

  /// Memoized init run: [ensurePermission] may race main.dart's post-frame
  /// [initialize] call, and running the body twice would double-request
  /// permissions and could dispatch a cold-start payload twice.
  Future<void>? _initFuture;

  /// True on platforms that ship a real notifications implementation here
  /// (Android / iOS / macOS / Linux). Web is excluded (main.dart skips init),
  /// and Windows has no registered plugin instance in this project, so calling
  /// into it would hit an unset `static late` platform instance and throw.
  static bool get _supportedPlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);

  void _dispatchPayload(String? payload) {
    if (payload == null) return;
    try {
      final data = Map<String, dynamic>.from(jsonDecode(payload));
      final handler = onNotificationOpened;
      if (handler == null) {
        // Nobody listening yet (cold start before the map mounted, or the
        // screen was disposed): keep the LAST tap for the next registrant
        // instead of dropping it.
        _pendingLaunchPayload = data;
        return;
      }
      handler(data);
    } catch (e) {
      // Never silently drop a tap: at least leave a trace to debug by.
      debugPrint('[notif] bad payload: $e');
    }
  }

  Future<void> initialize() {
    final inFlight = _initFuture;
    if (inFlight != null) return inFlight;
    final run = _initialize();
    _initFuture = run;
    return run.catchError((Object e) {
      // A failed init may be transient (plugin channel not up yet): clear the
      // memo so the next probe can retry instead of inheriting the failure.
      if (identical(_initFuture, run)) _initFuture = null;
      throw e;
    });
  }

  /// The cold-start tap is returned by getNotificationAppLaunchDetails for
  /// the WHOLE process lifetime, so a retried init after a failure would
  /// dispatch it a second time (and re-prompt for the OS permission). It is
  /// consumed once.
  bool _launchPayloadHandled = false;

  Future<void> _initialize() async {
    if (!_supportedPlatform) return;
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    // flutter_local_notifications throws if macOS/Linux are targeted without
    // their settings; the project ships macos/ and linux/ folders, so supply
    // them rather than letting init throw (main.dart swallows that throw and
    // notifications would silently never work there).
    const macSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    const linuxSettings = LinuxInitializationSettings(
      defaultActionName: 'Open',
    );
    const settings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
      macOS: macSettings,
      linux: linuxSettings,
    );

    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: (response) =>
          _dispatchPayload(response.payload),
    );

    // Handle a tap that COLD-STARTED the app: onDidReceiveNotificationResponse
    // only fires while the app is running, so without this the payload of a
    // tap that launched the app from terminated was discarded.
    try {
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final payload = launch?.didNotificationLaunchApp == true
          ? launch?.notificationResponse?.payload
          : null;
      if (payload != null && !_launchPayloadHandled) {
        _launchPayloadHandled = true;
        // Defer to the next frame so any screen that assigns
        // onNotificationOpened has had a chance to register.
        WidgetsBinding.instance.addPostFrameCallback((_) => _dispatchPayload(payload));
      }
    } catch (e) {
      debugPrint('[notif] launch-details lookup failed: $e');
    }

    await _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();

    _initialized = true;
  }

  /// Verifies that the OS will actually deliver this app's notifications,
  /// requesting the permission first if it has never been asked for.
  ///
  /// Returns true when notifications can be shown, false when the user has
  /// blocked them (or the status could not be verified). Callers MUST NOT
  /// persist an alert subscription when this returns false - the UI would
  /// claim an alert is armed that can never fire.
  ///
  /// Additive on purpose: [initialize], [showBusArrivalNotification] and
  /// [showSOSNotification] keep their existing signatures for other screens.
  Future<bool> ensurePermission() async {
    // No plugin implementation exists on web / Windows here, and init is a
    // no-op there - returning true would arm an alert that can never fire.
    if (!_supportedPlatform) return false;
    if (!_initialized) {
      // Init runs in a post-frame callback at startup: a permission check
      // racing it used to report false (and the map showed a false
      // "Notifications are blocked" snackbar) while the OS prompt was still
      // on screen. Give the shared init run a bounded chance to finish.
      try {
        await initialize().timeout(const Duration(seconds: 5));
      } catch (e) {
        debugPrint('[notif] permission probe before init finished: $e');
        return false;
      }
      if (!_initialized) return false;
    }
    try {
      // resolvePlatformSpecificImplementation matches on the target platform,
      // so a null here simply means "not this OS" - no dart:io import needed.
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (android != null) {
        final enabled = await android.areNotificationsEnabled();
        if (enabled == true) return true;
        final granted = await android.requestNotificationsPermission();
        if (granted != true) {
          debugPrint(
            '[notif] android notifications blocked '
            '(enabled: $enabled, granted: $granted)',
          );
        }
        return granted == true;
      }

      final ios = _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) {
        final permissions = await ios.checkPermissions();
        if (permissions?.isEnabled == true) return true;
        final granted = await ios.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        if (granted != true) {
          debugPrint('[notif] ios notifications blocked (granted: $granted)');
        }
        return granted == true;
      }

      // macOS / Linux use the Darwin/Linux permission model; the platform
      // instance exists there (we supplied settings above). Treat "resolved
      // some other implementation" as not verifiable rather than claiming it.
      return false;
    } catch (e) {
      // Never crash a toggle over the permission probe - but also never claim
      // a permission that could not be verified.
      debugPrint('[notif] permission check failed: $e');
      return false;
    }
  }

  Future<void> showBusArrivalNotification({
    required String stopName,
    required int etaMinutes,
    required int stopId,
    required int routeId,
    int busId = 0,
  }) async {
    // No plugin implementation exists on web (main.dart skips init there);
    // calling anyway would raise an unhandled MissingPluginException.
    if (!_supportedPlatform) return;
    const androidDetails = AndroidNotificationDetails(
      'bus_arrival',
      'Bus Arrival Alerts',
      channelDescription: 'Notifications when a bus is approaching your stop',
      importance: Importance.high,
      priority: Priority.high,
      icon: '@mipmap/ic_launcher',
    );
    const iosDetails = DarwinNotificationDetails();
    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    try {
      await _plugin.show(
        // stopId*1000+busId: Android keeps one slot per id, so the old
        // stopId-only id made a second bus's alert REPLACE the first one
        // instead of stacking. Stays far below 2^31 for realistic ids.
        stopId * 1000 + busId,
        '🚌 Bus approaching $stopName',
        etaMinutes == 0
            ? 'The bus is at the stop now'
            : 'Arriving in approximately $etaMinutes minutes',
        details,
        payload: '{"stop_id":$stopId,"route_id":$routeId}',
      );
    } catch (e) {
      // Callers are fire-and-forget (map_screen); an unhandled async throw
      // here would surface as a zone error. Log instead of crashing.
      debugPrint('[notif] bus-arrival show failed: $e');
    }
  }

  /// Stable notification id for a bus-live announcement: one slot per bus
  /// (a later announcement for the same bus replaces the old one), clear of
  /// the arrival scheme (< ~7 000 000) and the issue base (7 000 000+).
  static int busLiveNotificationId(int busId) => 8000000 + busId;

  /// "The bus just started on your route" - fires when a bus's FIRST fresh
  /// position lands while the student has the map open. This is the
  /// in-app half of the driver's Start Trip reaching students: real
  /// background push (app closed) needs FCM/OneSignal plus a server-side
  /// trigger on trips INSERT, which this project does not have yet.
  Future<void> showBusLiveNotification({
    required int busId,
    required String busNumber,
  }) async {
    if (!_supportedPlatform) return;
    final hasBus = busNumber.isNotEmpty;
    final androidDetails = AndroidNotificationDetails(
      'bus_live_alerts',
      'Bus Started Alerts',
      channelDescription: 'A bus started sharing its live position',
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      icon: '@mipmap/ic_launcher',
    );
    const iosDetails = DarwinNotificationDetails();
    final details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    try {
      await _plugin.show(
        busLiveNotificationId(busId),
        '🚌 Bus is live on your route',
        hasBus
            ? 'Bus $busNumber started sharing its position - open the map '
                'to see where it is.'
            : 'A bus started sharing its position - open the map to see '
                'where it is.',
        details,
        payload: '{"live_bus":$busId}',
      );
    } catch (e) {
      debugPrint('[notif] bus-live show failed: $e');
    }
  }

  /// "The bus stopped sharing" - the end-of-trip counterpart of
  /// [showBusLiveNotification], on the SAME notification id so it replaces
  /// the live notice in the tray instead of stacking next to it. Wording
  /// stays honest: a vanished feed can be an ended trip OR a dead GPS.
  Future<void> showBusOfflineNotification({
    required int busId,
    required String busNumber,
  }) async {
    if (!_supportedPlatform) return;
    final hasBus = busNumber.isNotEmpty;
    final androidDetails = AndroidNotificationDetails(
      'bus_live_alerts',
      'Bus Started Alerts',
      channelDescription: 'A bus started or stopped sharing its position',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      icon: '@mipmap/ic_launcher',
    );
    const iosDetails = DarwinNotificationDetails();
    final details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    try {
      await _plugin.show(
        busLiveNotificationId(busId),
        '🚌 Bus stopped sharing',
        hasBus
            ? 'Bus $busNumber is no longer live - the trip may have ended.'
            : 'A bus is no longer live - the trip may have ended.',
        details,
        payload: '{"live_bus":$busId}',
      );
    } catch (e) {
      debugPrint('[notif] bus-offline show failed: $e');
    }
  }

  Future<void> showSOSNotification() async {
    // Same platform guard as ensurePermission/showBusArrivalNotification:
    // the unawaited calls from map_screen/driver_dashboard would otherwise
    // raise an unhandled MissingPluginException on web.
    if (!_supportedPlatform) return;
    const androidDetails = AndroidNotificationDetails(
      'sos_alerts',
      'SOS Emergency Alerts',
      channelDescription: 'Emergency SOS alerts',
      importance: Importance.high,
      priority: Priority.max,
      icon: '@mipmap/ic_launcher',
    );
    const iosDetails = DarwinNotificationDetails();
    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    try {
      await _plugin.show(
        999,
        '🆘 SOS Alert Sent!',
        'Help is on the way. Your location has been shared.',
        details,
      );
    } catch (e) {
      debugPrint('[notif] sos show failed: $e');
    }
  }

  /// Stable notification id for a bus-issue report: derived from the row's
  /// primary key so the same report updates/cancels its own notification
  /// instead of stacking a second one. The 7 000 000 base keeps it clear
  /// of the arrival scheme (stopId * 1000 + busId, which lands under
  /// ~7 000 000 for any realistic stop id) and the fixed SOS id (999).
  static int busIssueNotificationId(int issueId) => 7000000 + issueId;

  /// Driver-reported bus problem (Fuel Empty / Bus Fault) — the student's
  /// copy of the admin's live-alert feed. Own channel so a student can mute
  /// bus problems without silencing SOS, mirroring showSOSNotification's
  /// platform guard (fire-and-forget from map_screen must not throw on web).
  Future<void> showBusIssueNotification({
    required int issueId,
    required bool isFuelEmpty,
    required String busNumber,
  }) async {
    if (!_supportedPlatform) return;
    // The bus_number snapshot can be empty (bus deleted after the report:
    // bus_id SET NULL), and both strings must still read as sentences.
    final hasBus = busNumber.isNotEmpty;
    final title = !hasBus
        ? (isFuelEmpty ? '⛽ Fuel Empty on your route' : '⚠️ Bus Fault on your route')
        : (isFuelEmpty
            ? '⛽ Fuel Empty — Bus $busNumber'
            : '⚠️ Bus Fault — Bus $busNumber');
    final body = !hasBus
        ? (isFuelEmpty
            ? 'The driver reported a bus on your route out of fuel. '
                'Expect delays — check the map for alternatives.'
            : 'The driver reported a problem with a bus on your route. '
                'Expect delays — check the map for updates.')
        : (isFuelEmpty
            ? 'The driver reported Bus $busNumber out of fuel on your route. '
                'Expect delays — check the map for alternatives.'
            : 'The driver reported a problem with Bus $busNumber on your route. '
                'Expect delays — check the map for updates.');
    final androidDetails = AndroidNotificationDetails(
      'bus_issue_alerts',
      'Bus Problem Alerts',
      channelDescription:
          'Driver-reported fuel and fault problems on your route',
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      icon: '@mipmap/ic_launcher',
    );
    const iosDetails = DarwinNotificationDetails();
    final details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    try {
      await _plugin.show(
        busIssueNotificationId(issueId),
        title,
        body,
        details,
        payload: '{"issue_id":$issueId}',
      );
    } catch (e) {
      debugPrint('[notif] bus-issue show failed: $e');
    }
  }

  /// Drops a bus-issue notification once the report is resolved (or leaves
  /// the active set) — a stale "out of fuel" in the tray after the admin
  /// cleared it is worse than no alert at all.
  Future<void> cancelBusIssueNotification(int issueId) async {
    if (!_supportedPlatform) return;
    try {
      await _plugin.cancel(busIssueNotificationId(issueId));
    } catch (e) {
      debugPrint('[notif] bus-issue cancel failed: $e');
    }
  }
}