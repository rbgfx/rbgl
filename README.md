<h1 align="center">RBGL</h1>

<p align="center">A pure Ruby software renderer with Cocoa, Wayland, X11, and headless file backends.</p>

<p align="center">
  <a href="https://rubygems.org/gems/rbgl"><img src="https://badge.fury.io/rb/rbgl.svg" alt="Gem Version"></a>
  <a href="https://rubygems.org/gems/rbgl"><img src="https://img.shields.io/gem/dt/rbgl?label=downloads" alt="Downloads"></a>
  <a href="https://www.ruby-lang.org/"><img src="https://img.shields.io/badge/ruby-%3E%3D3.1-CC342D?logo=ruby&amp;logoColor=white" alt="Ruby Version"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-750014.svg" alt="License"></a>
</p>

[Features](#features) · [Installation](#installation) · [Quick Start](#quick-start) · [3D scenes](#3d-scenes) · [Events](#events) · [Clipboard](#clipboard) · [File Backend](#file-backend)

***

RBGL (Ruby Graphics Library) is a pure Ruby software renderer with Cocoa, Wayland, X11, and headless file backends.

## Features

- Ruby-defined vertex and fragment stages with typed vertex layouts.
- Software rasterization for triangles, lines, and points, with depth and alpha blending.
- Cocoa, Wayland, X11, and headless file backends, and one for terminals.

## Installation

Add RBGL to your Gemfile:

```ruby
gem "rbgl"
```

Then run `bundle install`, or install it directly with `gem install rbgl`.

### Requirements

- Ruby 3.1 or newer
- macOS: the `metaco` gem for Cocoa windows
- Linux: a Wayland compositor or X11 server

## Quick Start

This complete example renders one triangle to `frames/frame_00000.ppm`. The file backend is useful for CI, image generation, and environments without a display server.

<!-- rbgl-doctest: file-triangle -->
```ruby
require "rbgl"

include Larb
include RBGL::Engine

window = RBGL::GUI::Window.new(
  width: 160,
  height: 120,
  backend: :file,
  output_dir: "frames",
  format: :ppm,
  max_frames: 1,
  target_fps: nil
)

pipeline = Pipeline.create do
  vertex do |input, _uniforms, output|
    output.position = input.position.to_vec4
    output.color = input.color
  end

  fragment do |input, _uniforms, output|
    output.color = input.color
  end
end
pipeline.cull_mode = :none

vertices = VertexBuffer.from_array(
  VertexLayout.position_color,
  [
    { position: Vec3[0.0, 0.7, 0.0], color: Color.red },
    { position: Vec3[-0.7, -0.7, 0.0], color: Color.green },
    { position: Vec3[0.7, -0.7, 0.0], color: Color.blue }
  ]
)

window.run do |context, _delta_time|
  context.clear(color: Color.from_hex("#101827"))
  context.bind_pipeline(pipeline)
  context.bind_vertex_buffer(vertices)
  context.draw_arrays(:triangles, 0, 3)
end
```

The same rendering code works in a native window by omitting the file-only options:

```ruby
window = RBGL::GUI::Window.new(
  width: 800,
  height: 600,
  title: "RBGL Triangle",
  backend: :auto
)
```

`:auto` chooses Cocoa on macOS and prefers Wayland before X11 on Linux. You can select `:cocoa`, `:wayland`, or `:x11` explicitly.

## 3D scenes

This complete example draws a textured, lit cube without a window and saves four views of it as `cube_0.png` to `cube_3.png`:

<!-- rbgl-doctest: cube -->
```ruby
require "rbgl"

include Larb
include RBGL::Engine

pipeline = Pipeline.create do
  vertex do |input, uniforms, output|
    output.position = uniforms.camera * uniforms.model * input.position.to_vec4
    output.normal = (uniforms.model * input.normal.to_vec4(0.0)).xyz
    output.uv = input.uv
  end

  fragment do |input, uniforms, output|
    light = max(dot(normalize(input.normal), uniforms.light), 0.0) * 0.8 + 0.2
    texel = texture(uniforms.checker, input.uv)
    output.color = Color.rgb(texel.r * light, texel.g * light, texel.b * light)
  end
end

vertices = [[0, 0, 1], [0, 0, -1], [1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0]].flat_map do |x, y, z|
  normal = Vec3[x, y, z]
  up = y.zero? ? Vec3[0, 1, 0] : Vec3[0, 0, 1]
  right = up.cross(normal)
  [[0, 1], [1, 1], [1, 0], [0, 0]].map do |u, v|
    { position: normal + right * (u * 2 - 1) + up * (1 - v * 2), normal: normal, uv: Vec2[u, v] }
  end
end
indices = 6.times.flat_map { |face| [0, 1, 2, 0, 2, 3].map { |corner| face * 4 + corner } }
checker = 4096.times.map { |i| (i % 64 / 8 + i / 512).even? ? [240, 200, 80, 255] : [60, 80, 160, 255] }

context = Context.new(width: 200, height: 200)
context.bind_pipeline(pipeline)
context.bind_vertex_buffer(VertexBuffer.from_array(VertexLayout.position_normal_uv, vertices))
context.bind_index_buffer(IndexBuffer.new(indices))
context.set_uniforms(
  camera: Mat4.perspective(Math::PI / 4, context.aspect_ratio, 0.1, 100) * Mat4.look_at(Vec3[0, 2, 6], Vec3.zero, Vec3.up),
  light: Vec3[0.4, 0.7, 0.6].normalize,
  checker: Texture.from_rgba_bytes(64, 64, checker.flatten.pack("C*"))
)

4.times do |view|
  context.clear(color: Color.from_hex("#101827"))
  context.set_uniform(:model, Mat4.rotation_y(view * Math::PI / 8))
  context.draw_elements(:triangles, indices.size)
  context.framebuffer.write("cube_#{view}.png")
end
```

- `VertexLayout` offers `position_only`, `position_color`, `position_normal_uv`, and `position_normal_uv_color`. Describe any other layout with a block, such as `VertexLayout.new { attribute :position, 3; attribute :normal, 3 }`.
- `draw_elements` draws the vertices that the index buffer names, and `draw_arrays` draws them in their order. Both accept `:triangles`, `:triangle_strip`, `:triangle_fan`, `:lines`, and `:points`.
- The depth test is on. Only triangles whose corners appear counterclockwise are drawn, unless you set `pipeline.cull_mode` to `:none` or `:front`. For translucent colors, set `pipeline.blend_mode = :alpha`, and draw from back to front. For fire, sparks, and other light, `:add` adds the color times its alpha to the picture. The order does not matter then, but set `pipeline.depth_write = false`, so that nothing hides the light behind it.
- Set `pipeline.wireframe = true` to draw only the edges of the triangles, for example to check a model.
- Lines on a surface have the same depth as the surface, which hides parts of them. Set `pipeline.depth_bias = -0.002` for the lines to move them a little toward the camera. Depths go from 0 to 1.
- For an image with a transparent background, clear with `Color.transparent`.
- `Framebuffer#write` saves `.png`, `.jpg`, `.bmp`, and `.ppm` files. It also takes a screenshot of a window with `window.context.framebuffer.write("shot.png")`. PNG files require the `tessel` gem, and JPEG files its version 0.5.0 or newer.
- [Riggle](https://github.com/rbgfx/riggle) loads OBJ and glTF models into these buffers, and the [Larb](https://github.com/rbgfx/larb) README shows how to find the object under the mouse.

Shaders run in Ruby for every pixel. Start programs with `ruby --yjit` to render about twice as fast.

## Several views in one image

`Context#viewport(x, y, width, height)` draws into a part of the image, for example for two players or a map in a corner. The numbers are pixels from the top left corner. Inside of the block, `clear` and `aspect_ratio` belong to that part too:

```ruby
views = [Vec3[0, 2, 6], Vec3[0, 6, 0.1]]
views.each_with_index do |eye, index|
  context.viewport(index * 100, 0, 100, 200) do
    context.clear(color: Color.from_hex(index.zero? ? "#101827" : "#1f2937"))
    context.set_uniform(:camera, Mat4.perspective(Math::PI / 4, context.aspect_ratio, 0.1, 100) * Mat4.look_at(eye, Vec3.zero, Vec3.up))
    context.draw_elements(:triangles, indices.size)
  end
end
```

## Smooth edges

Triangles have jagged edges, and fine textures flicker in the distance. To smooth both, render the image larger and shrink it with `Framebuffer#downsample`. This example renders 400x400 pixels and saves an image of 200x200:

<!-- rbgl-doctest: smooth -->
```ruby
require "rbgl"

include Larb
include RBGL::Engine

pipeline = Pipeline.create do
  vertex { |input, _uniforms, output| output.position = input.position.to_vec4 }
  fragment { |_input, _uniforms, output| output.color = Color.from_hex("#f0c850") }
end
corners = [[0.0, 0.8], [-0.7, -0.5], [0.8, -0.3]].map { |x, y| { position: Vec3[x, y, 0.0] } }

context = Context.new(width: 400, height: 400)
context.clear(color: Color.from_hex("#101827"))
context.bind_pipeline(pipeline)
context.bind_vertex_buffer(VertexBuffer.from_array(VertexLayout.position_only, corners))
context.draw_arrays(:triangles, 0, 3)
context.framebuffer.downsample(2).write("smooth.png")
```

The factor is a whole number that divides the width and the height. Each pixel of the result is the average of `factor` by `factor` pixels, and transparent pixels do not darken the edges next to them. A factor of 2 makes the fragment stage run four times as often, so this suits still images more than windows. Double `pipeline.point_size` as well. Lines become half as wide and paler.

## Points

`Pipeline#point_size=` sets the width and height in pixels of primitives drawn with `:points`. The default is 1.

```ruby
pipeline.point_size = 4
context.bind_pipeline(pipeline)
context.draw_arrays(:points, 0, particles.vertex_count)
```

## Textures

Load a PNG or JPEG file with `Texture.from_image` and pass it as a uniform:

```ruby
sprite = Texture.from_image("sprite.png")
sprite.wrap_s = :clamp
sprite.filter_mag = :nearest
context.set_uniform(:sprite, sprite)
```

Sample it with `texture` in a fragment stage. `(0, 0)` is the top-left corner of the image.

```ruby
fragment do |input, uniforms, output|
  output.color = texture(uniforms.sprite, input.uv)
end
```

`Texture.from_image` requires the `tessel` gem, and version 0.5.0 or newer for JPEG files. `Texture.from_ppm` reads PPM files, and `Texture.from_rgba_bytes(width, height, bytes)` takes top-down RGBA bytes from any other source.

## Shadows and other passes

A shader can use what another `Context` has drawn. This complete example first draws the scene from the lamp, where only the depth matters. The second pass looks up that depth to find the pixels that the lamp cannot see:

<!-- rbgl-doctest: shadow -->
```ruby
require "rbgl"

include Larb
include RBGL::Engine

ground = [[-3, 0, 3], [3, 0, 3], [3, 0, -3], [-3, 0, 3], [3, 0, -3], [-3, 0, -3]]
pyramid = [[-1, 1], [1, 1], [1, -1], [-1, -1], [-1, 1]].each_cons(2).flat_map { |(a, b), (c, d)| [[a, 0.5, b], [c, 0.5, d], [0, 2, 0]] }
base = [[-1, 0.5, 1], [1, 0.5, -1], [1, 0.5, 1], [-1, 0.5, 1], [-1, 0.5, -1], [1, 0.5, -1]]
vertices = (ground + pyramid + base).map.with_index do |corner, index|
  { position: Vec3[*corner], color: index < ground.size ? Color.from_hex("#c0c8d0") : Color.from_hex("#f0a040") }
end
buffer = VertexBuffer.from_array(VertexLayout.position_color, vertices)
lamp = Mat4.orthographic(-5, 5, -5, 5, 1, 20) * Mat4.look_at(Vec3[6, 6, 3], Vec3.zero, Vec3.up)

depth_pass = Context.new(width: 256, height: 256)
depth_pass.bind_pipeline(Pipeline.create do
  vertex { |input, uniforms, output| output.position = uniforms.lamp * input.position.to_vec4 }
  fragment { |_input, _uniforms, output| output.color = Color.white }
end)
depth_pass.bind_vertex_buffer(buffer)
depth_pass.set_uniform(:lamp, lamp)
depth_pass.draw_arrays(:triangles, 0, vertices.size)

context = Context.new(width: 320, height: 240)
context.clear(color: Color.from_hex("#101827"))
context.bind_pipeline(Pipeline.create do
  vertex do |input, uniforms, output|
    output.position = uniforms.camera * input.position.to_vec4
    output.seen = (uniforms.lamp * input.position.to_vec4).xyz * 0.5 + Vec3[0.5, 0.5, 0.5]
    output.color = input.color
  end

  fragment do |input, uniforms, output|
    seen = input.seen
    nearest = uniforms.shadows.get_depth((seen.x * 256).to_i, ((1 - seen.y) * 256).to_i)
    light = seen.z > nearest + 0.01 ? 0.4 : 1.0
    output.color = Color.rgb(input.color.r * light, input.color.g * light, input.color.b * light)
  end
end)
context.bind_vertex_buffer(buffer)
context.set_uniforms(
  camera: Mat4.perspective(Math::PI / 4, context.aspect_ratio, 0.1, 100) * Mat4.look_at(Vec3[-3, 5, 7], Vec3.zero, Vec3.up),
  lamp: lamp,
  shadows: depth_pass.framebuffer
)
context.draw_arrays(:triangles, 0, vertices.size)
context.framebuffer.write("shadow.png")
```

`Framebuffer#get_depth(x, y)` counts from the top left. It returns 0 for the nearest depth, 1 for the farthest, and `Float::INFINITY` where nothing is drawn. Points are placed from -1 to 1, so the example halves them and adds 0.5. The 0.01 keeps surfaces from shading themselves.

To change a finished picture, for example to blur it, make a texture of its colors with `Texture.from_rgba_bytes(width, height, context.framebuffer.to_rgba_bytes)`, and draw that on two triangles that fill the next context.

## Fragment discard

Call `discard` in a fragment stage to drop the fragment. Neither color nor depth is written, so cut-out sprites work without sorting:

```ruby
fragment do |input, uniforms, output|
  texel = texture(uniforms.sprite, input.uv)
  discard if texel.a < 0.5
  output.color = texel
end
```

## Events

Register portable event handlers with `Window#on`. Keyboard events use symbols on every native backend.

```ruby
window.on(:key_press) do |event|
  window.stop if %i[escape q].include?(event.key)
end

window.on(:mouse_move) do |event|
  puts "Mouse: #{event.x}, #{event.y}"
end

window.on(:resize) do |event|
  puts "Size: #{event.width}x#{event.height}"
end
```

Supported portable event types include `:key_press`, `:key_release`, `:mouse_press`, `:mouse_release`, `:mouse_move`, `:scroll`, `:focus`, `:blur`, `:resize`, and `:close`. Mouse coordinates use a top-left origin. Scroll events provide `dx` and `dy`; a positive `dy` scrolls up. The backends of this gem send about 10 for one step of a mouse wheel and smaller values for touchpads, so scale a zoom with `event.dy / 10.0`. The operating system may accelerate fast scrolling. Key, mouse button, `:mouse_move`, and `:scroll` events include `modifiers`, an array of `:shift`, `:control`, `:option`, and `:command`. On X11 and Wayland, `:option` is the Alt key and `:command` is the Super key.

`:mouse_press` and `:mouse_release` provide `button_name`, which is `:left`, `:middle`, `:right`, or `nil` for any other button. `button` is the native number, and differs between backends: the left button is 0 on Cocoa and 1 on X11 and Wayland.

Use `Window#key_down?` for movement that continues while a key is held. All keys count as released when the window loses focus.

```ruby
window.run do |context, delta_time|
  camera_x -= speed * delta_time if window.key_down?(:left)
  camera_x += speed * delta_time if window.key_down?(:right)
end
```

`Window#mouse_down?` and `Window#mouse_position` do the same for the mouse. This orbits a camera while the left button is held:

```ruby
yaw = pitch = 0.0
distance = 5.0
last = nil
window.on(:scroll) { |event| distance *= 0.9**(event.dy / 10.0) }

window.run do |context, _delta_time|
  position = window.mouse_position
  if last && window.mouse_down?(:left)
    yaw -= (position[0] - last[0]) * 0.01
    pitch = (pitch + (position[1] - last[1]) * 0.01).clamp(-1.5, 1.5)
  end
  last = position

  eye = Larb::Vec3[Math.sin(yaw) * Math.cos(pitch), Math.sin(pitch), Math.cos(yaw) * Math.cos(pitch)] * distance
  context.set_uniform(:view, Larb::Mat4.look_at(eye, Larb::Vec3.zero, Larb::Vec3.up))
end
```

`mouse_down?` takes `:left`, `:middle`, `:right`, or the native number of any other button. `mouse_position` is an `[x, y]` array, or `nil` until the first mouse event. Handle `:mouse_press` to notice clicks that are shorter than one frame.

`Window#poll_events_raw` returns these normalized events as hashes when a manual loop is more convenient. Resize events
update the window, context, and backend dimensions without invoking registered event handlers.

## File drop

A `:file_drop` event reports the files and folders that the user dragged onto the window, so that a viewer can open them. `paths` is an array of absolute paths, and `x` and `y` are the position of the drop:

```ruby
window.on(:file_drop) do |event|
  path = event.paths.find { |name| name.downcase.end_with?(".png", ".jpg") }
  texture = RBGL::Engine::Texture.from_image(path) if path
end
```

File drops work on Cocoa with metaco 0.6.0 or newer. Other windows refuse the files and send no event.

## Full screen and cursor

Set `Window#fullscreen=` to cover the whole screen or to restore the window, and `Window#cursor_visible=` to hide the mouse cursor over the window:

```ruby
window.cursor_visible = false
window.on(:key_press) do |event|
  window.fullscreen = !window.fullscreen? if event.key == :f
end
```

The switch sends a `:resize` event, and the framebuffer grows to the size of the screen, which takes longer to render. Set a [resolution](#resolution) to keep the speed. On Wayland and X11 the compositor or window manager applies the switch, so `fullscreen?` changes a moment later, or not at all if it refuses.

- Cocoa requires a metaco version newer than 0.3.0. The setters raise `RBGL::GUI::BackendUnavailable` with an older one.
- On Wayland, a cursor that you show again appears at once only if the compositor supports the `cursor-shape-v1` protocol. Otherwise it may stay hidden until the pointer leaves the window.
- The file backend and other backends without a screen ignore both settings, and `fullscreen?` stays `false`.

## Resolution

By default a program draws every pixel of its window, so a window that grows makes each frame slower. Pass `resolution: [width, height]` to always draw the same number of pixels. The window scales the picture up or down to its size:

```ruby
window = RBGL::GUI::Window.new(width: 960, height: 720, resolution: [480, 360])
window.on(:key_press) { |event| window.fullscreen = !window.fullscreen? if event.key == :f }

window.run do |context, _delta_time|
  context.clear(color: Larb::Color.black)
  x, y = window.mouse_position
  context.framebuffer.set_pixel(x.floor, y.floor, Larb::Color.white) if x
end
```

- `width` and `height` are the first size of the window. The context, `window.width`, `window.height`, `set_pixels`, and all mouse positions and movements use the resolution, and no `:resize` events arrive.
- The picture keeps its proportions, with black bars at two sides if the window has other proportions. A mouse position over a bar is below 0 or past the last pixel.
- The pixels are not smoothed. Whole multiples, such as 960x720 for 480x360, make all of them equally large.

A spinning cube in a full-screen window of 1512x982 pixels takes about a quarter of the CPU time with a resolution of 480x360.

## Mouse capture

`Window#mouse_delta` is the `[dx, dy]` that the mouse moved to the right and down since the last frame. Set `Window#mouse_captured=` to hide the cursor and lock it in place, so that the movement does not end at the edge of the screen. This looks around like a first-person game. Press Escape to release the mouse, and click to capture it again:

```ruby
yaw = pitch = 0.0
eye = Larb::Vec3[0, 1, 5]
window.mouse_captured = true if window.mouse_capture_available?
window.on(:key_press) { |event| window.mouse_captured = false if event.key == :escape && window.mouse_captured? }
window.on(:mouse_press) { window.mouse_captured = true if window.mouse_capture_available? }

window.run do |context, _delta_time|
  if window.mouse_captured? || window.mouse_down?(:left)
    dx, dy = window.mouse_delta
    yaw += dx * 0.003
    pitch = (pitch - dy * 0.003).clamp(-1.5, 1.5)
  end
  forward = Larb::Vec3[Math.sin(yaw) * Math.cos(pitch), Math.sin(pitch), -Math.cos(yaw) * Math.cos(pitch)]
  context.set_uniform(:view, Larb::Mat4.look_at(eye, eye + forward, Larb::Vec3.up))
end
```

A captured mouse is free while the window has no focus. `mouse_position` stays the same while the mouse is captured.

Capturing works on Cocoa with a metaco version newer than 0.4.0. Elsewhere `mouse_capture_available?` is `false`, and `mouse_captured=` raises `RBGL::GUI::BackendUnavailable`. `mouse_delta` works on every backend with a mouse, and the example then follows the mouse while the left button is held.

## Clipboard

`Window#clipboard_text` returns the text that the user copied, or `nil` if the clipboard holds no text, and `Window#clipboard_text=` copies text:

```ruby
window.on(:key_press) do |event|
  next unless window.clipboard_available? && event.modifiers.intersect?(%i[command control])

  window.clipboard_text = "Copied from RBGL" if event.key == :c
  puts window.clipboard_text if event.key == :v
end
```

The clipboard works on X11, and on Cocoa with a metaco version newer than 0.4.0. Elsewhere `clipboard_available?` is `false`, and both methods raise `RBGL::GUI::BackendUnavailable`.

X11 does not store a copied text. The window hands it out when another program pastes, so the text is gone once the window closes, unless a clipboard manager kept it. The render loop answers these requests. In a loop of your own, call `step` or `poll_events_raw` regularly.

## Raw RGBA pixels

`Window#set_pixels` accepts exactly `width * height * 4` bytes in RGBA order and works with Cocoa, Wayland, X11, and the file backend:

```ruby
rgba = "\xFF\x00\x00\xFF" * (window.width * window.height)
window.set_pixels(rgba)
```

Pass `format: :bgra` for BGRA bytes, which is the order that CPU shaders built with [RLSL](https://github.com/rbgfx/rlsl) write:

```ruby
buffer = "\0".b * (window.width * window.height * 4)
shader.render(buffer, window.width, window.height, { time: 0.0 })
window.set_pixels(buffer, format: :bgra)
```

Metal compute support is an optional Cocoa capability. Check `window.metal_available?` before using `window.native_handle`; other backends return `false` and `nil` through the window facade.

## Render loop

The native render loop is capped at 60 fps by default. Set `target_fps: 30` to choose another limit or `target_fps: nil` to disable throttling. `window.fps` reports a moving one-second average, while `window.dropped_frames` counts rejected presents.

`run` draws every frame, even when nothing changes. Pass `wait: true` in a viewer or an editor that draws only after input. It draws the first frame, sleeps without using the CPU, and draws again after the next event:

```ruby
window.run(wait: true) do |context, _delta_time|
  context.clear(color: window.mouse_down?(:left) ? Larb::Color.red : Larb::Color.black)
end
```

`delta_time` includes the time spent waiting. In a loop of your own, call `Window#wait_events(timeout)` between frames. It returns `true` when an event is ready for `step` or `poll_events_raw`, and `false` after `timeout` seconds, for example to update a clock. Without a timeout it waits for the next event. On Cocoa both need a metaco version newer than 0.3.0. With an older one, and on backends that cannot wait, they draw up to 60 frames per second.

`Window#run` is intentionally one-shot: it closes its backend when the loop exits or raises. Create a new `Window` instead of calling `run` twice.

## Terminal backend

`backend: :terminal` draws in the terminal instead of a window, also over SSH, and reads the keyboard and the mouse there. It needs the [termvas](https://github.com/rbgfx/termvas) gem:

```ruby
window = RBGL::GUI::Window.new(width: 160, height: 90, backend: :terminal)
```

The other keywords go to `Termvas::Backend.new`, such as `protocol: :kitty`. Ctrl-C closes the window. The key of the space bar is `:" "` there, and `:space` elsewhere.

## File backend

The file backend creates `output_dir` automatically and stops after one frame by default.

```ruby
window = RBGL::GUI::Window.new(
  width: 320,
  height: 240,
  backend: :file,
  output_dir: "renders",
  format: :bmp,
  max_frames: 10
)
```

Supported formats are `:ppm`, `:bmp`, and optional `:png` and `:jpg`. For PPM, select `ppm_mode: :ascii` or `ppm_mode: :binary`. PNG output requires the `tessel` gem, and JPEG output its version 0.5.0 or newer. Set `max_frames: nil` only when an unlimited output sequence is intentional.

## Examples and development

- `ruby examples/triangle_basic.rb` renders a PPM without opening a window.
- `ruby examples/triangle_window.rb` opens the portable native triangle demo.
- `ruby examples/cube_spinning.rb` renders an indexed 3D-style scene.
- `bundle exec rake test` runs the test suite and README doctest.
- `bundle exec rake lint` runs RuboCop correctness checks.
- `RBGL_BENCH_ITERATIONS=10 bundle exec ruby bench/renderer_bench.rb` runs renderer benchmarks.

Use `rbgl doctor` or `rbgl doctor --json` to inspect native backend availability.

## Contributing

Bug reports and pull requests are welcome at [rbgfx/rbgl](https://github.com/rbgfx/rbgl).

## License

RBGL and the examples distributed in this repository are available under the [MIT License](LICENSE).
The file backend writes PPM and BMP directly, and delegates PNG and JPEG output to the
optional `tessel` gem when `format: :png` or `format: :jpg` is selected.
