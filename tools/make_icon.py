#!/usr/bin/env python3
"""重新生成 App 图标：裁剪 kissqy/Microduck-kissqy 的 docs/assets/build-robot.jpg（作者实机照片）。

用法：python3 tools/make_icon.py <Microduck-kissqy 仓库目录>
输出 1024×1024、RGB（无透明通道）PNG。需要 Pillow。
"""
import pathlib, sys
from PIL import Image

repo = pathlib.Path(sys.argv[1])
src = repo / 'docs/assets/build-robot.jpg'  # sha256 6054c452e5ce9286b1d11e1c8bc480ccec95c8dcd5fbf30b4f3d0496d2dd9b8e
out = pathlib.Path(__file__).resolve().parent.parent / 'App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png'
im = Image.open(src).convert('RGB')
im.crop((395, 60, 985, 650)).resize((1024, 1024), Image.LANCZOS).convert('RGB').save(out, optimize=True)
print(out)
