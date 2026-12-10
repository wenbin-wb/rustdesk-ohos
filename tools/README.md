# System symbols

Every name `$r('sys.symbol.<name>')` accepts in this SDK, 4042 of them, one per line.

## Why this file exists

The SDK does not ship a readable list. The names are validated at compile time, and an unknown one
fails the build with `Unknown resource name` — so before this file the only way to learn whether a
symbol existed was to write it into a page and compile.

The list is extracted from the resource registry the compiler itself checks against:

```
<sdk>/openharmony/toolchains/id_defined.json     record[].type === "symbol"
```

That registry also holds this SDK's colours, floats, strings, media and patterns, which is why it is
the authority rather than a documentation page or the symbol font's own metadata (the font carries
glyph ids, not names).

## Regenerating

After an SDK upgrade:

```powershell
node -e "const fs=require('fs');const j=JSON.parse(fs.readFileSync(process.argv[1],'utf8'));console.log(Object.values(j.record).filter(e=>e.type==='symbol').map(e=>e.name).sort().join('\n'))" "<sdk>/openharmony/toolchains/id_defined.json" > tools/system-symbols.txt
```

## Using it

```
rg -i '^(device|pc|laptop|computer)' tools/system-symbols.txt
```

A name being listed means the compiler will accept it. It says nothing about what the glyph looks
like — that still needs a device, or the HarmonyOS symbol gallery.

## brand/

应用图标的生成管线：app_icon.svg 是源，icon_gen.py 按 core/res/icon.png 量出的比例画多边形，4 倍超采样后输出前景/背景两张 PNG（鸿蒙分层图标）。用法见脚本头部的说明。
