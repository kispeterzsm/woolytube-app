import 'package:permission_handler/permission_handler.dart';

/// What the owner answered when asked for call access.
enum PhonePermissionResult { granted, denied, permanentlyDenied }

/// Android's phone permission (READ_PHONE_STATE), which "Pause while the
/// phone rings" needs to see the phone ring. Android shows it as "make and
/// manage phone calls". A fake in tests.
abstract interface class PhonePermission {
  Future<bool> isGranted();

  /// Shows Android's permission prompt unless the answer is already known.
  Future<PhonePermissionResult> request();

  /// WoolyTube's page in Android's settings, where a permission denied for
  /// good can still be allowed.
  Future<void> openSettings();
}

class PlatformPhonePermission implements PhonePermission {
  const PlatformPhonePermission();

  @override
  Future<bool> isGranted() async {
    final status = await Permission.phone.status;
    return status.isGranted || status.isLimited;
  }

  @override
  Future<PhonePermissionResult> request() async {
    // Below Android 12 the call state needs no permission, but asking keeps
    // one flow on every version and the grant does no harm.
    final status = await Permission.phone.request();
    if (status.isGranted || status.isLimited) {
      return PhonePermissionResult.granted;
    }
    if (status.isPermanentlyDenied) {
      return PhonePermissionResult.permanentlyDenied;
    }
    return PhonePermissionResult.denied;
  }

  @override
  Future<void> openSettings() async {
    await openAppSettings();
  }
}
