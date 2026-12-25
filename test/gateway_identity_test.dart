import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_identity.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// 网关多用户：身份与能力模型、对 403 错误体的翻译。
/// 能力名必须与网关 `internal/auth/caps.go` 一致，改这里先改网关。
void main() {
  group('GatewayIdentity', () {
    test('主人带全部能力时摘要就是「全部权限」', () {
      final identity = GatewayIdentity.fromJson({
        'name': 'owner',
        'role': 'owner',
        'capabilities': GatewayCapability.all,
        'serverReadOnly': false,
      });

      expect(identity.isOwner, isTrue);
      expect(identity.displayLabel, '主人');
      expect(identity.summary, '全部权限');
      expect(identity.canLibraryWrite, isTrue);
    });

    test('游客按实际能力列出能做什么、不能做什么', () {
      final identity = GatewayIdentity.fromJson({
        'name': 'xiaoming',
        'role': 'guest',
        'capabilities': ['read', 'library-read', 'backup'],
        'serverReadOnly': false,
      });

      expect(identity.isOwner, isFalse);
      expect(identity.displayLabel, '游客 xiaoming');
      expect(identity.canRead, isTrue);
      expect(identity.canBackup, isTrue);
      expect(identity.canLibraryWrite, isFalse);
      expect(
        identity.summary,
        '听歌、下载到手机；看服务器库；云备份自己的歌单和收藏；不能把歌曲存到服务器库',
      );
    });

    test('没有任何能力时也给人话，不是空白', () {
      final identity = GatewayIdentity.fromJson({
        'name': 'nobody',
        'role': 'guest',
        'capabilities': <String>[],
      });

      expect(identity.summary, '没有可用权限；不能把歌曲存到服务器库');
    });

    test('老网关的 ownerAll 拥有全部能力', () {
      expect(GatewayIdentity.ownerAll.canOps, isTrue);
      expect(GatewayIdentity.ownerAll.canAccount, isTrue);
      expect(GatewayIdentity.ownerAll.serverReadOnly, isFalse);
      expect(GatewayIdentity.ownerAll.summary, '全部权限');
    });
  });

  group('writeBlockReason', () {
    test('能写服务器库时不拦', () {
      expect(writeBlockReason(null), isNull);
      expect(writeBlockReason(GatewayIdentity.ownerAll), isNull);
    });

    test('服务器总开关只读时优先说只读，而不是怪身份', () {
      const identity = GatewayIdentity(
        name: 'xiaoming',
        role: 'guest',
        capabilities: {GatewayCapability.read, GatewayCapability.backup},
        serverReadOnly: true,
      );

      expect(writeBlockReason(identity), contains('只读'));
    });

    test('只是身份缺能力时点出称呼', () {
      const identity = GatewayIdentity(
        name: 'xiaoming',
        role: 'guest',
        capabilities: {GatewayCapability.read},
        serverReadOnly: false,
      );

      expect(writeBlockReason(identity), contains('游客 xiaoming'));
      expect(writeBlockReason(identity), contains('没有把歌曲存到服务器库的权限'));
    });
  });

  group('网关 403 错误体', () {
    test('forbidden_capability：带出缺的能力并通知刷新身份', () {
      var refreshed = 0;
      final error = GatewayClient.mapGatewayErrorBody(
        403,
        {
          'error': {
            'code': 'forbidden_capability',
            'message': '当前身份没有「写服务器库」权限',
            'hint': '让主人在网关管理页 /admin 打开这项能力，或改用主人令牌',
            'requiredCapability': 'library-write',
            'requestId': 'req-1',
          },
        },
        onCapabilityDenied: () => refreshed++,
      );

      expect(error.kind, GatewayErrorKind.forbiddenCapability);
      expect(error.statusCode, 403);
      expect(error.code, 'forbidden_capability');
      expect(error.requiredCapability, 'library-write');
      expect(error.requestId, 'req-1');
      expect(error.message, contains('当前身份没有「写服务器库」权限'));
      expect(error.message, contains('网关管理页 /admin'));
      expect(refreshed, 1);
    });

    test('只有主人能用的接口：forbidden，不误报为缺能力', () {
      var refreshed = 0;
      final error = GatewayClient.mapGatewayErrorBody(
        403,
        {
          'error': {'code': 'forbidden', 'message': '只有主人令牌可以执行这个操作'},
        },
        onCapabilityDenied: () => refreshed++,
      );

      expect(error.kind, GatewayErrorKind.forbidden);
      expect(error.code, 'forbidden');
      expect(refreshed, 0);
    });

    test('普通 500 仍是 server，保留 code 便于排查', () {
      final error = GatewayClient.mapGatewayErrorBody(500, {
        'error': {'code': 'upstream_error', 'message': '上游不可用'},
      });

      expect(error.kind, GatewayErrorKind.server);
      expect(error.code, 'upstream_error');
      expect(error.message, '上游不可用');
    });
  });
}
