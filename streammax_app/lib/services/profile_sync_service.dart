// My Profile naam -> Abdul ka Firebase (Firestore).
//
// Asaan samjho:
// - User profile mein naam likhe to yahan se Firestore mein
//   save hota hai, mobile model ke sath.
// - Naam badle to purana naam history mein reh jata hai,
//   current naam naya ho jata hai. Kuch delete nahi hota.
// - Sirf teen cheezein jati hain: naam, mobile model, time.
//   Koi email, number, location ya watch history nahi jati.
// - Firebase band/offline ho to app nahi rukti; naam phone
//   par pehle hi save ho chuka hota hai, sync background mein
//   hota hai aur Firestore offline queue khud bhej deta hai.
//
// Firestore mein aisa dikhega:
//   profile_users/{deviceId}
//     currentName: "Ali"
//     deviceModel: "TECNO CK6n"
//     updatedAt: <time>
//     name_history/{autoId}
//       name: "Ali"
//       deviceModel: "TECNO CK6n"
//       createdAt: <time>
//
// deviceId phone par bana hua random number hai (koi personal
// maloomat nahi), sirf is liye ke ek hi phone ke purane naam
// ek hi jagah history mein jama hon.
//
// ZAROORI (ek dafa, Firebase Console mein): Firestore Database
// banana aur rules lagana Abdul ko khud karna hai, warna write
// reject hoga. Steps FIREBASE-PROFILE.md mein likhe hain.

import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ProfileSyncService {
  ProfileSyncService._();

  static const MethodChannel _networkChannel =
      MethodChannel('com.waiz.streammax/network');
  static const String _kDeviceIdKey = 'sm_profile_device_id';

  /// Naam Firebase mein bhejo. Background mein chalao
  /// (unawaited), UI kabhi is ka wait nahi karti.
  static Future<void> syncName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    try {
      // Firebase ready na ho to ek dafa init try karo; phir bhi
      // na ho to chup chaap wapas, app par koi asar nahi.
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp()
            .timeout(const Duration(seconds: 10));
      }
      final deviceId = await _deviceId();
      final model = await _deviceModel();
      final userDoc =
          FirebaseFirestore.instance.collection('profile_users').doc(deviceId);

      // Ek hi batch: current naam update + history mein naya
      // record. Purane history record kabhi change/delete
      // nahi hote, is liye purana naam hamesha record rehta hai.
      final batch = FirebaseFirestore.instance.batch();
      batch.set(
        userDoc,
        {
          'currentName': trimmed,
          'deviceModel': model,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
      batch.set(userDoc.collection('name_history').doc(), {
        'name': trimmed,
        'deviceModel': model,
        'createdAt': FieldValue.serverTimestamp(),
      });
      await batch.commit().timeout(const Duration(seconds: 15));
    } catch (e) {
      // Console mein Firestore/rules na bane hon to yahan
      // permission-denied ayega. App phir bhi chalti rahegi;
      // FIREBASE-PROFILE.md walay steps ke baad sync hoga.
      debugPrint('[ProfileSync] Firebase sync nahi hua: $e');
    }
  }

  /// Phone ka random device number, pehli dafa banta hai,
  /// phir phone par hi save rehta hai.
  static Future<String> _deviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_kDeviceIdKey);
    if (saved != null && saved.isNotEmpty) return saved;
    final random = Random.secure();
    final id = List.generate(
      24,
      (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[random.nextInt(36)],
    ).join();
    await prefs.setString(_kDeviceIdKey, id);
    return id;
  }

  /// Mobile model, masalan "TECNO CK6n". Native side se ata
  /// hai; na mile to "Unknown" likha jayega, sync rukega nahi.
  static Future<String> _deviceModel() async {
    try {
      final model =
          await _networkChannel.invokeMethod<String>('getDeviceModel');
      final trimmed = model?.trim() ?? '';
      return trimmed.isEmpty ? 'Unknown' : trimmed;
    } catch (_) {
      return 'Unknown';
    }
  }
}
