import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:workspace_pilot/performance/performance_state.dart';
import 'package:workspace_pilot/pets/pet_pack.dart';
import 'package:workspace_pilot/pets/pet_pack_validator.dart';
import 'package:workspace_pilot/pets/pet_prefs.dart';
import 'package:workspace_pilot/pets/pet_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../performance/support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<PetPrefs> loadPrefs(Map<String, Object> initial, {DeviceTier tier = DeviceTier.high}) async {
    SharedPreferences.setMockInitialValues(initial);
    final container = ProviderContainer(
      overrides: [
        performanceChannelProvider.overrideWithValue(FakePerformanceChannel(Future.value(snapshot(tier)))),
      ],
    );
    addTearDown(container.dispose);
    container.listen(petPrefsProvider, (_, _) {});
    await pumpEventQueue();
    return container.read(petPrefsProvider);
  }

  test('gugugaga-penguin is defaultPetId and first in builtInPets', () {
    expect(defaultPetId, 'gugugaga-penguin');
    expect(builtInPets.first, 'gugugaga-penguin');
    expect(builtInPets, containsAll(['gugugaga-penguin', 'deepy-whale', 'whale-girl', 'pink-fish']));
  });

  test('gugugaga-penguin asset pack parses and passes strict validation', () {
    final dir = Directory('assets/pets/gugugaga-penguin');
    final manifest = File('${dir.path}/pack.json');
    expect(manifest.existsSync(), isTrue);

    final json = jsonDecode(manifest.readAsStringSync()) as Map<String, Object?>;
    final parsed = PetPack.parse(json, dir: dir.path);
    expect(parsed.id, 'gugugaga-penguin');
    expect(parsed.scale, 2);
    expect(parsed.pixelArt, isFalse);
    expect(parsed.canvas, const Size(160, 160));
    expect(parsed.baseline, 152);

    final sheets = <String, Uint8List>{};
    for (final anim in parsed.animations.values) {
      sheets.putIfAbsent(anim.sheet, () => File('${dir.path}/${anim.sheet}').readAsBytesSync());
    }

    final validated = PetPackValidator.validateParts(json, sheets, profile: PetValidationProfile.local);
    expect(validated.pack.id, 'gugugaga-penguin');
    expect(validated.dropped, isEmpty);
    for (final state in PetStateName.values) {
      expect(validated.pack.animFor(state).frames, isNotEmpty, reason: state.name);
    }
    expect(validated.pack.reactions.keys, containsAll(['tapLeft', 'tickle', 'drag']));
  });

  group('PetPrefs migration to gugugaga-penguin', () {
    const keys = PetPrefsController.keys;

    test('fresh full phone defaults to gugugaga-penguin', () async {
      final prefs = await loadPrefs({});
      expect(prefs.loaded, isTrue);
      expect(prefs.packId, 'gugugaga-penguin');
      expect(prefs.packExplicit, isFalse);
    });

    for (final legacy in ['deepy-whale', 'pink-fish']) {
      test('migrates persisted $legacy once to gugugaga-penguin', () async {
        final prefs = await loadPrefs({keys.pack: legacy});
        expect(prefs.loaded, isTrue);
        expect(prefs.packId, 'gugugaga-penguin');
        expect(prefs.packExplicit, isTrue);

        final stored = await SharedPreferences.getInstance();
        expect(stored.getString(keys.pack), 'gugugaga-penguin');
        expect(stored.getBool(keys.migratedGugugaga), isTrue);
      });
    }

    for (final kept in ['whale-girl', noPetId]) {
      test('preserves $kept during migration', () async {
        final prefs = await loadPrefs({keys.pack: kept});
        expect(prefs.packId, kept);
        final stored = await SharedPreferences.getInstance();
        expect(stored.getBool(keys.migratedGugugaga), isTrue);
      });
    }

    test('respects legacy selection if chosen after migration ran', () async {
      final prefs = await loadPrefs({keys.pack: 'pink-fish', keys.migratedGugugaga: true});
      expect(prefs.packId, 'pink-fish');
      expect(prefs.packExplicit, isTrue);
    });
  });
}
