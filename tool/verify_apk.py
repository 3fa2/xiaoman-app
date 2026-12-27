# -*- coding: utf-8 -*-
"""交付前 APK 校验：libapp.so 必须存在（防 AOT 任务静默跳过 → 启动 SIGSEGV），
版本号/签名可另走 aapt/apksigner。用法：python tool/verify_apk.py <apk路径>"""
import sys
import zipfile

# libapp.so 低于该值（KB）视为空壳，按缺失处理
MIN_LIBAPP_KB = 1024


def main():
    if len(sys.argv) < 2:
        print('用法: python tool/verify_apk.py <apk>')
        sys.exit(2)
    apk = sys.argv[1]
    try:
        z = zipfile.ZipFile(apk)
    except Exception as e:
        print('[FAIL] 打不开 APK：%s' % e)
        sys.exit(1)
    names = z.namelist()
    libapp = sorted(
        n for n in names if n.startswith('lib/') and n.endswith('/libapp.so')
    )
    libflutter = sorted(
        n for n in names if n.startswith('lib/') and n.endswith('/libflutter.so')
    )
    abis = sorted(n.split('/')[1] for n in libapp)
    ok = True
    if not libapp:
        print('[FAIL] libapp.so 缺失 —— Dart AOT 快照未打包，装上必闪退！')
        print('       处理：flutter clean 后重新 build；构建完必须重跑本脚本。')
        ok = False
    else:
        # abis 与 libapp 均已排序，zip 配对不会错位
        for abi, n in zip(abis, libapp):
            size_kb = z.getinfo(n).file_size // 1024
            if size_kb < MIN_LIBAPP_KB:
                print(
                    '[FAIL] libapp.so (%s) 只有 %dKB —— 疑似空壳，按缺失处理'
                    % (abi, size_kb)
                )
                ok = False
            else:
                print('[OK] libapp.so: %s (%dKB)' % (abi, size_kb))
    if not libflutter:
        print('[FAIL] libflutter.so 缺失')
        ok = False
    else:
        print('[OK] libflutter.so:', ', '.join(n.split('/')[1] for n in libflutter))
    # 增量构建可能仅打入 AOT 和引擎，遗漏 SQLite、字体或整个资源目录。
    required = [
        'assets/flutter_assets/AssetManifest.bin',
        'assets/flutter_assets/NativeAssetsManifest.json',
        'assets/flutter_assets/FontManifest.json',
        'assets/flutter_assets/CHANGELOG.md',
        'assets/flutter_assets/third_party/fonts/PlusJakartaSans.ttf',
        'assets/flutter_assets/packages/phosphor_flutter/lib/fonts/Phosphor.ttf',
    ]
    for abi in ('arm64-v8a', 'armeabi-v7a', 'x86_64'):
        for library in ('libapp.so', 'libflutter.so', 'libsqlite3.so'):
            required.append(f'lib/{abi}/{library}')
    missing = [name for name in required if name not in names or not z.getinfo(name).file_size]
    if missing:
        print('[FAIL] 缺失或空文件:', ', '.join(missing))
        ok = False
    else:
        print('[OK] Flutter 资源、字体、更新记录和三种架构的 SQLite 库齐全')
    z.close()
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
