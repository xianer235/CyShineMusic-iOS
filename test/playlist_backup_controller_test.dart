import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/api/dio_factory.dart';
import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/core/sync/playlist_backup_controller.dart';
import 'package:cy_shine_music/core/sync/playlist_backup_merge.dart';
import 'package:cy_shine_music/features/playlists/playlist_models.dart';
import 'package:cy_shine_music/features/playlists/playlist_store.dart';

/// 备份控制器跑在真容器里，只有「服务器」被换成一个内存假实现 ——
/// 要守住的是「本地 → 服务器」和「服务器 → 本地」这两条路真的通了，
/// 而不是再测一遍合并规则（那部分在 playlist_backup_merge_test 里）。
class _FakeGateway extends GatewayClient {
  // 用 io 适配器：测试宿主机没有 Cupertino 的原生库，走系统适配器会直接抛错。
  _FakeGateway()
    : super(
        const GatewayConfig(baseUrl: 'http://test', token: 't'),
        adapterMode: NetworkAdapterMode.io,
      );

  AppStateRecord record = AppStateRecord.empty;
  int writes = 0;

  @override
  Future<AppStateRecord> readAppState(String name) async => record;

  @override
  Future<AppStateRecord> writeAppState(
    String name, {
    required int baseRev,
    required Object data,
  }) async {
    writes++;
    record = AppStateRecord(
      rev: record.rev + 1,
      updatedAt: DateTime.now(),
      data: data,
    );
    return record;
  }
}

LocalPlaylist _playlist(String id, {DateTime? updatedAt}) {
  return LocalPlaylist(
    id: id,
    name: id,
    tracks: const [],
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: updatedAt ?? DateTime.utc(2026, 1, 2),
  );
}

Future<ProviderContainer> _container(
  _FakeGateway gateway, {
  List<LocalPlaylist> local = const [],
  Map<String, Object> extraPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues({
    if (local.isNotEmpty)
      localPlaylistsStorageKey: [
        for (final playlist in local) jsonEncode(playlist.toJson()),
      ],
    ...extraPrefs,
  });
  final preferences = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      gatewayClientProvider.overrideWithValue(gateway),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('首次进入把本地歌单传到服务器', () async {
    final gateway = _FakeGateway();
    final container = await _container(gateway, local: [_playlist('a')]);

    await container.read(playlistBackupControllerProvider.future);
    await pumpEventQueue();

    expect(gateway.writes, 1);
    final payload = PlaylistBackupPayload.tryDecode(gateway.record.data)!;
    expect(payload.playlists.map((p) => p.id), ['a']);
  });

  test('服务器上的歌单会补到本机', () async {
    final gateway = _FakeGateway();
    gateway.record = AppStateRecord(
      rev: 3,
      updatedAt: DateTime.now(),
      data: PlaylistBackupPayload(
        playlists: [_playlist('from-server')],
      ).toJson(),
    );
    final container = await _container(gateway);

    await container.read(playlistBackupControllerProvider.future);
    await pumpEventQueue();

    final local = container.read(localPlaylistsProvider);
    expect(local.map((p) => p.id), contains('from-server'));
  });

  test('关掉开关后不再上传', () async {
    final gateway = _FakeGateway();
    final container = await _container(
      gateway,
      local: [_playlist('a')],
      extraPrefs: {'playlist_backup_enabled_v1': false},
    );

    await container.read(playlistBackupControllerProvider.future);
    await pumpEventQueue();
    expect(gateway.writes, 0);

    final state = container.read(playlistBackupControllerProvider).valueOrNull;
    expect(state?.enabled, isFalse);
    expect(state?.phase, PlaylistBackupPhase.disabled);
  });

  test('开关打开后补传一次', () async {
    final gateway = _FakeGateway();
    final container = await _container(
      gateway,
      local: [_playlist('a')],
      extraPrefs: {'playlist_backup_enabled_v1': false},
    );
    await container.read(playlistBackupControllerProvider.future);
    await pumpEventQueue();
    expect(gateway.writes, 0);

    await container
        .read(playlistBackupControllerProvider.notifier)
        .setEnabled(true);
    await pumpEventQueue();

    expect(gateway.writes, 1);
    expect(
      container.read(playlistBackupControllerProvider).valueOrNull?.enabled,
      isTrue,
    );
  });
}
