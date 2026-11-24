# Making your own wallpapers

Aloe Engine can show four kinds of wallpaper besides the built-in eye:

| Kind | Files | Cost |
| --- | --- | --- |
| **GIF** | an animated gif | Next to nothing: macOS's own animation plays it, on a loop |
| **Picture** | png, jpg, heic, tiff, bmp, webp | Nothing once shown |
| **Video** | mp4, mov, m4v (H.264 or HEVC) | Low: the Mac's video decoder plays it, muted, on a loop |
| **Shader** | a `.metal` file | Depends on your shader; drawn at 60 fps |

## Adding one

Use any of these:

- **Drag and drop** a file or a wallpaper folder onto the **Installed** grid in the library.
- Click the **Add your own** tile, or **Add ▸ Add Picture, Video or Shader…**, and choose files.
- **Add ▸ New Shader** makes a starter shader and opens it in your editor.
- From a terminal:

  ```bash
  ~/Applications/"Aloe Engine.app"/Contents/MacOS/AloeEngine --add ~/Movies/rain.mp4 ~/Pictures/hills.heic
  ```

Aloe Engine copies what you add, so you can move or delete the original afterwards. Double-click a tile, or click **Apply**, to put it on the desktop.

Right-click one of your own for **Edit Shader**, **Show in Finder** and **Move to Trash**.

## Where they live

Your wallpapers are kept in:

```
~/Library/Application Support/Aloe Engine/Wallpapers/
```

**Add ▸ Open Wallpapers Folder** opens it. Rebuilding or reinstalling the app never touches this folder. Each wallpaper is a folder of its own:

```
my-wallpaper/
  wallpaper.json   what it is (required)
  wallpaper.mp4    the picture, video or shader it names
  preview.png      the tile's picture (optional)
```

You can make a folder by hand too, then drop it on the library or copy it into the folder above. The library sees changes within a second.

## wallpaper.json

```json
{
  "title": "Rain on Glass",
  "author": "You",
  "description": "Shown in the library's sidebar.",
  "type": "video",
  "file": "wallpaper.mp4",
  "fit": "fill"
}
```

| Key | Required | Meaning |
| --- | --- | --- |
| `file` | yes | The picture, video or `.metal` file, in the same folder. |
| `type` | no | `image` (pictures and GIFs), `video` or `shader`. Left out, it's worked out from the file's extension. |
| `title` | no | The name on the tile. Defaults to the folder's name. |
| `author`, `description` | no | Shown in the sidebar. |
| `fit` | no | For pictures, GIFs and videos. `fill` (default) covers the screen and crops the edges. `fit` shows all of it, with black bars. `stretch` fills the screen without keeping its shape. |

`preview.png` is optional. A picture uses itself as its preview. Videos and shaders show a black tile without one, and the sidebar plays them live either way.

## Writing a shader

A shader wallpaper is a Metal file with one function, `wallpaper`. Aloe Engine runs it for every pixel, every frame:

```metal
float4 wallpaper(float2 uv, constant AloeInput& in) {
    float pulse = 0.5 + 0.5 * sin(in.time);
    return float4(0.3 * pulse, 0.1, 0.5, 1.0);
}
```

Don't write `#include <metal_stdlib>` or `using namespace metal;`. Aloe Engine adds them before your file, together with what it hands you:

| Input | Type | Meaning |
| --- | --- | --- |
| `uv` | `float2` | This pixel, from (0, 0) at the top left to (1, 1) at the bottom right |
| `in.resolution` | `float2` | The size it's drawn at, in pixels |
| `in.time` | `float` | Seconds since it started |
| `in.mouse` | `float2` | The pointer while it's over the desktop, 0–1 from the top left |
| `in.click` | `float2` | Where the bare desktop was last clicked, 0–1 from the top left |
| `in.clickAge` | `float` | Seconds since that click (very large if there hasn't been one) |

Return red, green and blue from 0 to 1. Alpha is ignored and the wallpaper is always opaque.

You can put helper functions above `wallpaper` (mark them `static`), and any `metal_stdlib` function is available. To keep circles round on a wide screen, scale x by `in.resolution.x / in.resolution.y`, as the starter does.

**Live editing.** Save the file and the library's preview reloads within a second. If the shader is on the desktop, the desktop reloads too. If it doesn't compile, the sidebar shows the compiler's message with line numbers that match your file, and the wallpaper stays black until you fix it.

**An example.** [`examples/purple-tide`](examples/purple-tide) is a complete shader wallpaper that uses the pointer and clicks. Drop the folder on the library to try it.

### Keeping it light

Aloe Engine keeps itself under about 8% CPU and 8% GPU. For shaders it does this by drawing at fewer pixels (down to half each way) while the frame rate stays at 60 fps. It also draws only the parts of the desktop no window covers, and stops altogether when none is visible.

A shader that is expensive even at half size will go over that budget. Things that help:

- Avoid long loops (ray marching with hundreds of steps, many octaves of noise).
- Return early for pixels that are plain background.
- Check the cost in the library's status line at the top: it shows the wallpaper's own CPU % and GPU %, and late frames.

## Videos

- Use H.264 or HEVC in mp4 or mov. The Mac decodes both in hardware, so a looping video costs very little.
- Sound is always muted.
- For a seamless loop, make the last frame lead into the first.
- A video the size of your screen at 30 or 60 fps looks best. Much bigger files only cost memory.
