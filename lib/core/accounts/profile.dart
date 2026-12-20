// Original installs keep their original unprefixed keys and database file.
class Profile {
  static String id = '';
  static const pref = 'timeanchor_profile';
  static String key(String base) => id.isEmpty ? base : 'profile_${id}_$base';
  static bool valid(String id) => RegExp(r'^[a-f0-9]{64}$').hasMatch(id);
}
