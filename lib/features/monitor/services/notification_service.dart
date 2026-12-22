import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../domain/alert_event.dart';

/// Shows native system notifications for intraday stock alerts.
///
/// Uses `flutter_local_notifications` 23.x, where initialization is done with
/// the named `settings:` parameter of [FlutterLocalNotificationsPlugin.initialize]
/// and Android-only operations go through
/// `resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()`.
///
/// Every platform channel call is wrapped in `try/catch` and failures are only
/// logged with [debugPrint]. This keeps desktop/test environments (where no
/// plugin implementation exists and calls throw `MissingPluginException`) from
/// crashing the app.
class NotificationService {
  NotificationService({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  bool _initialized = false;

  /// Android notification channel used for all stock alerts.
  static const String alertChannelId = 'stock_alerts';
  static const String alertChannelName = '股票预警';
  static const String alertChannelDescription = '持仓急涨急跌、止盈止损与 ETF 溢价提醒';

  /// Android channel created during [init] with maximum importance, sound and
  /// vibration enabled.
  static final AndroidNotificationChannel alertChannel =
      AndroidNotificationChannel(
        alertChannelId,
        alertChannelName,
        description: alertChannelDescription,
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: Int64List.fromList(<int>[0, 400, 200, 400]),
        showBadge: true,
      );

  /// Chinese display labels for each alert type, used in notification titles.
  static const Map<AlertType, String> alertTypeLabels = <AlertType, String>{
    AlertType.rapidSurge: '急涨预警',
    AlertType.rapidDrop: '急跌预警',
    AlertType.dailySurge: '今日大涨预警',
    AlertType.dailyDrop: '今日大跌预警',
    AlertType.takeProfit: '止盈提醒',
    AlertType.stopLoss: '止损预警',
    AlertType.etfPremiumHigh: 'ETF溢价预警',
  };

  /// Initializes the plugin, requests notification permissions on iOS via
  /// [DarwinInitializationSettings] and creates the Android alert channel.
  ///
  /// Safe to call multiple times; subsequent calls are no-ops.
  Future<void> init() async {
    if (_initialized) {
      return;
    }
    try {
      const InitializationSettings settings = InitializationSettings(
        // The project does not ship a dedicated notification drawable, so the
        // launcher icon is used (explicitly supported by the plugin docs).
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: true,
          requestBadgePermission: true,
          requestSoundPermission: true,
          defaultPresentAlert: true,
          defaultPresentSound: true,
          defaultPresentBadge: true,
          defaultPresentBanner: true,
          defaultPresentList: true,
        ),
      );

      await _plugin.initialize(settings: settings);

      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.createNotificationChannel(alertChannel);

      _initialized = true;
    } catch (error, stackTrace) {
      debugPrint('NotificationService.init failed: $error\n$stackTrace');
    }
  }

  /// Displays a system notification for [event].
  ///
  /// The title contains the security name, 6-digit code and the Chinese alert
  /// type (e.g. `⚠️ 深信服(300454) 急跌预警`); the body is [event.message].
  /// `critical` alerts use a higher Android priority and an alarm category.
  Future<void> showStockAlert(AlertEvent event) async {
    if (!_initialized) {
      await init();
    }

    final title = buildTitle(event);
    try {
      await _plugin.show(
        id: notificationIdFor(event),
        title: title,
        body: event.message,
        notificationDetails: buildNotificationDetails(event),
        payload: '${event.type.name}:${event.fullSymbol}',
      );
    } catch (error, stackTrace) {
      debugPrint(
        'NotificationService.showStockAlert failed: $error\n$stackTrace',
      );
    }
  }

  /// Builds the notification title for [event], e.g.
  /// `⚠️ 深信服(300454) 急跌预警`.
  static String buildTitle(AlertEvent event) {
    final code = extractCode(event.fullSymbol);
    final label = alertTypeLabels[event.type] ?? event.type.name;
    return '⚠️ ${event.name}($code) $label';
  }

  /// Derives a distinct notification id from [event]'s fields so that every
  /// alert is shown separately instead of overwriting an earlier one.
  static int notificationIdFor(AlertEvent event) {
    final hash = Object.hash(
      event.fullSymbol,
      event.type.name,
      event.tier,
      event.createdAt.millisecondsSinceEpoch,
    );
    return hash & 0x7fffffff;
  }

  /// Platform-specific notification details for [event].
  @visibleForTesting
  static NotificationDetails buildNotificationDetails(AlertEvent event) {
    final isCritical = event.severity == AlertSeverity.critical;
    final title = buildTitle(event);

    final AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          alertChannelId,
          alertChannelName,
          channelDescription: alertChannelDescription,
          importance: Importance.max,
          priority: isCritical ? Priority.max : Priority.high,
          playSound: true,
          enableVibration: true,
          channelShowBadge: true,
          onlyAlertOnce: false,
          autoCancel: true,
          ticker: title,
          visibility: NotificationVisibility.public,
          category: isCritical
              ? AndroidNotificationCategory.alarm
              : AndroidNotificationCategory.message,
          styleInformation: BigTextStyleInformation(event.message),
        );

    const DarwinNotificationDetails darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentSound: true,
      presentBadge: true,
      presentBanner: true,
      presentList: true,
      threadIdentifier: alertChannelId,
    );

    return NotificationDetails(android: androidDetails, iOS: darwinDetails);
  }

  /// Extracts the 6-digit code from a market-prefixed symbol such as
  /// `sh300454`; falls back to [fullSymbol] when no code is present.
  static String extractCode(String fullSymbol) {
    final match = RegExp(r'(\d{6})$').firstMatch(fullSymbol.trim());
    return match?.group(1) ?? fullSymbol;
  }

  /// Shows a generic info notification (announcement / research / auto-review
  /// results). Uses a deterministic [id] so repeated titles overwrite each
  /// other instead of flooding the shade.
  Future<void> showInfoNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    if (!_initialized) {
      await init();
    }
    try {
      await _plugin.show(
        id: id & 0x7fffffff,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            alertChannelId,
            alertChannelName,
            channelDescription: alertChannelDescription,
            importance: Importance.high,
            priority: Priority.high,
            styleInformation: BigTextStyleInformation(body),
          ),
          iOS: const DarwinNotificationDetails(
            presentAlert: true,
            presentSound: true,
            presentBadge: true,
            presentBanner: true,
            presentList: true,
            threadIdentifier: alertChannelId,
          ),
        ),
      );
    } catch (error, stackTrace) {
      debugPrint(
        'NotificationService.showInfoNotification failed: $error\n$stackTrace',
      );
    }
  }
}
