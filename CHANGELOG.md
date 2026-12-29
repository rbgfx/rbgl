# Changelog

## 1.6.0 - 2026-12-30

- Draw several views into one image with `Context#viewport`, for example for two players or a map in a corner.

## 1.5.0 - 2026-12-28

- Print the help with `rbgl help` too, as the other commands of rbgfx do.
- Draw in the terminal with `Window.new(backend: :terminal)`, for example over SSH. It needs the termvas gem.
- Draw lines, edges, and decals in front of the surface that they lie on with `Pipeline#depth_bias=`.
- Skip the fragment stage for points of a line that something hides, as triangles do.

## 1.4.1 - 2026-12-26

- List the names that exist when a shader reads an unknown attribute, varying, or uniform.
- Read opaque RGBA pixels in about half the time, as in `Framebuffer.from_rgba_bytes`.
- Shrink most images with `Framebuffer#downsample` in a quarter of the time with YJIT, and in 60% of it without.

## 1.4.0 - 2026-12-26

- Draw only the edges of triangles with `Pipeline#wireframe=`.
- Turn photos upright in `Texture.from_image`. Photos from a phone lay on their side.

## 1.3.0 - 2026-12-25

- Load photos as textures with `Texture.from_image`, which reads PNG, JPEG, BMP, and PPM files. `from_png` still works. JPEG files need tessel 0.5.0 or newer.
- Save JPEG files with `Framebuffer#write` and with `format: :jpg` of the file backend.
- Create textures from RGBA bytes in about half the time.

## 1.2.1 - 2026-12-25

- Describe contexts, framebuffers, textures, and buffers in one line at a prompt, as in `#<RBGL::Engine::Context 320x240>`. The inspection of this context had over 8 million characters.

## 1.2.0 - 2026-12-25

- Add `resolution:` to `Window.new`. The program always draws that many pixels, and the window scales the picture to its size, also in full screen, so the frame rate stays the same when the window grows. Mouse positions are in pixels of the picture.
- Support `Window#clipboard_text`, `Window#clipboard_text=`, and `Window#clipboard_available?` on X11.
- Emit `:file_drop` with the paths of files that the user drops on a Cocoa window, with metaco 0.6.0 or newer.
- Report the right vertical mouse position on Cocoa for events that arrive together with a new window size.
- Fill every pixel on an edge that two triangles share exactly once. Rounding errors left single pixels empty, or drew them twice, where such an edge ran through the centers of pixels. Triangle corners now lie on a grid of 1/4096 pixel, so colors in an image can differ by one step from earlier versions.
- Add the blend mode `:add` for fire, sparks, and other light.
- Keep the color of translucent pixels that are drawn with `blend_mode = :alpha` on a transparent background. They were too dark in PNG files. Pictures with an opaque background stay the same.
- Name the missing stage when a pipeline without a vertex or fragment stage draws.
- Draw indexed meshes with many small triangles 10 to 20% faster. The images are the same.

## 1.1.0 - 2026-12-24

- Add `Window#run(wait: true)` and `Window#wait_events` for programs that draw only after input. They sleep until the next event instead of drawing the same frame 60 times per second.
- Add `Window#clipboard_text`, `Window#clipboard_text=`, and `Window#clipboard_available?` for Cocoa with a metaco version newer than 0.4.0.
- Name punctuation, keypad, volume, Japanese, menu, and F13 to F20 keys, Super, and AltGr on every native backend that has them. `key` was a native number for these keys on X11 and Wayland, and for some of them on Cocoa. `keycode` still is.
- Add `modifiers` to key and mouse events on X11, and make `modifiers` an array of `:shift`, `:control`, `:option`, and `:command` on Wayland, as on Cocoa. It was a hash of bit masks in Wayland key events.
- Add `Window#fullscreen=`, `Window#fullscreen?`, and `Window#cursor_visible=` on Cocoa, X11, and Wayland.
- Add `Framebuffer#downsample` for images with smooth edges.
- Add `Framebuffer#write` to save an image as PNG, BMP, or PPM, with or without a window.
- Add `Window#key_down?` for held keys.
- Add `Window#mouse_down?` and `Window#mouse_position` for dragging and pointing in the render loop.
- Add `Window#mouse_delta` for the movement of the mouse since the last frame, and `Window#mouse_captured=`, `Window#mouse_captured?`, and `Window#mouse_capture_available?` for camera controls on Cocoa with a metaco version newer than 0.4.0.
- Emit `:focus` and `:blur` on Wayland and X11.
- Add `button_name` to mouse button events. It is `:left`, `:middle`, or `:right` on every native backend, while the numbers in `button` differ.
- Print the version with `rbgl --version`, and report every wrong option without a backtrace.
- Add `Texture.from_png` and `Texture.from_rgba_bytes`.
- Accept BGRA bytes with `Window#set_pixels(buffer, format: :bgra)`. The RLSL examples use it; they showed red and blue swapped.
- Add `discard` to fragment shaders.
- Add `Pipeline#point_size` for drawing points larger than one pixel.
- Saturate non-finite shader colors instead of raising `FloatDomainError`: infinities clamp to the channel limits and NaN becomes 0.
- Convert framebuffers to RGBA, BGRA, PPM, and BMP faster, and scale high-DPI Cocoa frames faster.
- Present an unchanged picture without converting and scaling its pixels again. Programs that keep drawing the same frame use far less CPU time.
- Rasterize triangles faster. Fragments that fail the depth test no longer run the fragment shader.
- Read shader inputs and sample linear textures faster.
- Access and interpolate shader attributes, clip triangles, and call `min` and `max` with numbers faster.
- Interpolate numeric array attributes on primitives that cross the view frustum instead of snapping to one endpoint.
- Reject empty textures and P6 samples above the declared maximum, and sample non-finite texture coordinates at 0 instead of raising `FloatDomainError`.
- Draw lines on the pixels that contain their endpoints. Lines were shifted by up to one pixel and vanished in the last half pixel of the right and bottom edges.
- Emit the documented `:scroll` event on Wayland and X11. Wayland `:mouse_scroll` and X11 wheel button presses are still reported.

## 1.0.2 - 2026-09-26

- Reject non-finite vertex components and invalid depth buffer values before rendering.

## 1.0.1 - 2026-09-25

- Add PNG output and frame-limited file rendering.
- Add a non-blocking window frame step API.
- Fixed perspective depth interpolation, shared-edge coverage, NPOT mipmaps, repeat filtering, and shader numeric edge cases.
- Fix native window resize, close, and Wayland disconnect handling.
- Reject invalid vertex layouts, draw ranges, and texture mutations earlier.

## 1.0.0 - 2026-04-05

- Removed the legacy `Window#on_key`, `Window#on_mouse`, and `Window#on_resize` aliases. Register handlers with `window.on(:key_press)`, `window.on(:mouse_move)`, `window.on(:resize)`, and the other event types directly.
- Removed the legacy `backend: :native` alias. Use `backend: :auto` for automatic native backend selection.
- Changed file backend binary PPM output to `format: :ppm, ppm_mode: :binary`. The old `format: :ppm_binary` option is no longer accepted.
- Added a runtime dependency on `rlsl`, so existing applications need it resolved during install and bundle steps.
- Added binary (`P6`) and text (`P3`) PPM texture loading via `RBGL::Engine::Texture.from_ppm`, and added ASCII or binary PPM output selection for the file backend.
- Added `RBGL::GUI::Window#dropped_frames` so applications can detect failed presents, including Wayland backpressure cases.
- Improved automatic native backend selection on Linux: RBGL now prefers Wayland when available, falls back to X11 when needed, and raises clearer `BackendUnavailable` errors when no display server can be used.
- Improved rendering correctness with view-frustum clipping for triangles, lines, and points, perspective-correct interpolation, point rasterization fixes, and pipeline render-state handling.
- Tightened validation across pipelines, shaders, vertex buffers, textures, sampler settings, mipmaps, and texture writes so invalid rendering inputs fail earlier with explicit errors.

## 0.1.0 - 2026-01-04

- Initial release.
