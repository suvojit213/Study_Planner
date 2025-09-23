import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_ringtone_player/flutter_ringtone_player.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../database/database_helper.dart';
import '../models/study_session.dart';
import '../models/subject.dart';
import 'settings_service.dart';

@pragma('vm:entry-point')
void alarmCallback(int id) async {
  print('Alarm fired! ID: $id');
  
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  
  final prefs = await SharedPreferences.getInstance();
  final subjectJson = prefs.getString('alarm_subject_$id');
  final startTimeMs = prefs.getInt('alarm_start_time_$id');
  final sessionId = prefs.getInt('alarm_session_id_$id');
  
  if (subjectJson != null && startTimeMs != null && sessionId != null) {
    // Update the study session in database
    final dbHelper = DatabaseHelper();
    final duration = DateTime.now().millisecondsSinceEpoch - startTimeMs;
    final durationMinutes = duration ~/ (1000 * 60);
    
    try {
      final session = await dbHelper.getStudySession(sessionId);
      if (session != null) {
        final updatedSession = session.copyWith(
          endTime: DateTime.now(),
          durationMinutes: durationMinutes,
          isCompleted: true,
        );
        await dbHelper.updateStudySession(updatedSession);
      }
    } catch (e) {
      print('Error updating session: $e');
    }
    
    // Show notification and play alarm
    await _showAlarmNotification(id, subjectJson, durationMinutes);
    
    // Clean up alarm data
    await prefs.remove('alarm_subject_$id');
    await prefs.remove('alarm_start_time_$id');
    await prefs.remove('alarm_session_id_$id');
    await prefs.setBool('alarm_completed_$id', true);
  }
}

Future<void> _showAlarmNotification(int id, String subjectJson, int durationMinutes) async {
  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();
  
  // Initialize notifications
  const AndroidInitializationSettings initializationSettingsAndroid =
      AndroidInitializationSettings('@mipmap/ic_launcher');
  const InitializationSettings initializationSettings =
      InitializationSettings(android: initializationSettingsAndroid);
  await flutterLocalNotificationsPlugin.initialize(initializationSettings);
  
  // Get alarm sound
  final settingsService = SettingsService();
  final customAlarmSound = await settingsService.getAlarmSound();
  final defaultAlarmSound = await settingsService.getDefaultAlarmSound();
  final alarmSound = customAlarmSound ?? defaultAlarmSound;
  
  // Create high-priority notification channel for alarms
  const AndroidNotificationChannel channel = AndroidNotificationChannel(
    'study_alarm_channel',
    'Study Alarms',
    description: 'Alarms for completed study targets',
    importance: Importance.max,
    playSound: true,
    enableVibration: true,
    enableLights: true,
    ledColor: Color.fromARGB(255, 255, 0, 0),
  );
  
  await flutterLocalNotificationsPlugin
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(channel);
  
  final AndroidNotificationDetails androidPlatformChannelSpecifics =
      AndroidNotificationDetails(
    'study_alarm_channel',
    'Study Alarms',
    channelDescription: 'Alarms for completed study targets',
    importance: Importance.max,
    priority: Priority.high,
    fullScreenIntent: true,
    category: AndroidNotificationCategory.alarm,
    visibility: NotificationVisibility.public,
    sound: alarmSound != null ? UriAndroidNotificationSound(alarmSound) : null,
    playSound: true,
    enableVibration: true,
    enableLights: true,
    ledColor: const Color.fromARGB(255, 255, 0, 0),
    ledOnMs: 1000,
    ledOffMs: 500,
    ongoing: true,
    autoCancel: false,
    showWhen: true,
    when: DateTime.now().millisecondsSinceEpoch,
  );
  
  const NotificationDetails platformChannelSpecifics =
      NotificationDetails(android: androidPlatformChannelSpecifics);
  
  // Extract subject name from JSON (simple approach)
  final subjectName = subjectJson.contains('"name":')
      ? subjectJson.split('"name":"')[1].split('"')[0]
      : 'Unknown Subject';
  
  await flutterLocalNotificationsPlugin.show(
    id,
    'Target Completed! 🎉',
    'You completed your study target for $subjectName! ($durationMinutes minutes)',
    platformChannelSpecifics,
  );
  
  // Also try to play ringtone directly
  try {
    FlutterRingtonePlayer().playAlarm();
  } catch (e) {
    print('Error playing ringtone: $e');
  }
}

class AlarmService {
  static const int _baseAlarmId = 1000;
  static int _currentAlarmId = _baseAlarmId;
  
  static Future<void> initialize() async {
    if (Platform.isAndroid) {
      await AndroidAlarmManager.initialize();
    }
  }
  
  static Future<int?> scheduleAlarm({
    required Subject subject,
    required Duration targetDuration,
    required int sessionId,
  }) async {
    if (!Platform.isAndroid) {
      print('AlarmService only works on Android');
      return null;
    }
    
    try {
      final alarmId = _currentAlarmId++;
      final targetTime = DateTime.now().add(targetDuration);
      final prefs = await SharedPreferences.getInstance();
      
      // Store alarm data
      await prefs.setString('alarm_subject_$alarmId', subject.toJson());
      await prefs.setInt('alarm_start_time_$alarmId', DateTime.now().millisecondsSinceEpoch);
      await prefs.setInt('alarm_session_id_$alarmId', sessionId);
      await prefs.setBool('alarm_completed_$alarmId', false);
      
      // Schedule the exact alarm
      final success = await AndroidAlarmManager.oneShotAt(
        targetTime,
        alarmId,
        alarmCallback,
        exact: true,
        wakeup: true,
        rescheduleOnReboot: true,
      );
      
      if (success) {
        print('Alarm scheduled successfully for ${targetTime.toString()} with ID: $alarmId');
        await prefs.setInt('active_alarm_id', alarmId);
        return alarmId;
      } else {
        print('Failed to schedule alarm');
        return null;
      }
    } catch (e) {
      print('Error scheduling alarm: $e');
      return null;
    }
  }
  
  static Future<void> cancelAlarm(int? alarmId) async {
    if (!Platform.isAndroid || alarmId == null) return;
    
    try {
      await AndroidAlarmManager.cancel(alarmId);
      final prefs = await SharedPreferences.getInstance();
      
      // Clean up alarm data
      await prefs.remove('alarm_subject_$alarmId');
      await prefs.remove('alarm_start_time_$alarmId');
      await prefs.remove('alarm_session_id_$alarmId');
      await prefs.remove('alarm_completed_$alarmId');
      await prefs.remove('active_alarm_id');
      
      print('Alarm cancelled: $alarmId');
    } catch (e) {
      print('Error cancelling alarm: $e');
    }
  }
  
  static Future<void> cancelAllAlarms() async {
    if (!Platform.isAndroid) return;
    
    try {
      final prefs = await SharedPreferences.getInstance();
      final activeAlarmId = prefs.getInt('active_alarm_id');
      
      if (activeAlarmId != null) {
        await cancelAlarm(activeAlarmId);
      }
      
      // Clean up any remaining alarm data
      final keys = prefs.getKeys().where((key) => key.startsWith('alarm_')).toList();
      for (String key in keys) {
        await prefs.remove(key);
      }
    } catch (e) {
      print('Error cancelling all alarms: $e');
    }
  }
  
  static Future<bool> isAlarmCompleted(int alarmId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('alarm_completed_$alarmId') ?? false;
  }
  
  static Future<int?> getActiveAlarmId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt('active_alarm_id');
  }
}