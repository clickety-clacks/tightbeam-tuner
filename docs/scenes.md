# Scenes in Tuner

In Tuner on Apple Vision Pro, a chat reply can put a scene in the room: points, shapes, icons, lines and text that the person moves by hand, while a script keeps the rest in step. This page is all you need to write one.

Put one fenced code block in your reply. The fence is `tuner-scene` and then the scene's name. The body is JavaScript that calls `scene({...})` once.

````
```tuner-scene Lever
scene({
  things: {
    pivot:  { shape: 'circle', at: [0, 0, 0], size: 0.012 },
    handle: { shape: 'circle', at: [0.15, 0.05, 0], size: 0.02, color: '#ffb347', grab: true },
    arm:    { line: 'straight', width: 0.003 },
    label:  { text: '', at: [0, 0, 0], size: 0.02 },
  },
  update(t) {
    t.arm.points = [t.pivot.at, t.handle.at]
    t.label.text = length(sub(t.handle.at, t.pivot.at)).toFixed(2) + ' m'
    t.label.at = add(t.handle.at, [0, 0.03, 0])
  },
})
```
````

## Space

Units are meters. `[0, 0, 0]` is a comfortable spot in front of the person, about 0.8 m away, where the scene first appears. x is right, y is up, z is toward them. A scene 0.3 to 0.7 wide fits well. `at: [x, y, z]` in `scene({...})` shifts the whole scene, for example to put two side by side.

## Things

Each thing has an ID you choose, and is one of these:

| Thing | Written as |
|---|---|
| Straight line | `line: 'straight'`, `points: [p, p, ...]` |
| Smooth line through points | `line: 'smooth'`, `points: [p, p, ...]` |
| Bezier curve | `line: 'bezier'`, `spans: [[start, control, control, end], ...]` |
| Arc | `line: 'arc'`, `center`, `axis`, `start` (a point on it), `angle` in degrees |
| Shape | `shape:` `'circle'`, `'ring'`, `'square'`, `'triangle'`, `'diamond'`, `'pentagon'`, `'hexagon'` or `'star'`, with `at` |
| Icon | `icon:` an SF Symbols name such as `'star.fill'`, with `at` |
| Text | `text: 'Hello'`, with `at`; `\n` starts a new line |
| Text along a line | `text: 'Hello'`, `along:` the ID of a line; it sits on the middle of the line |

Shapes, icons and text always face the person.

- All things: `color` (`'#ffb347'`, or a name such as `'orange'`; white if left out), `opacity` (0 to 1).
- Shapes, icons and text: `size` in meters (0.02 if left out). It is a shape's or icon's height, and the type size of text. 0.015 to 0.03 suits points and labels.
- Lines: `width` in meters (0.002 if left out), or `widthAngle` in degrees of view for a line that looks as thin from anywhere; `softness` (0 to 1) and `glow` (0 for none, about 0.5 for a clear one). `closed: true` joins the ends of a straight or smooth line.
- `grab: true` lets the person pinch the thing and move it in 3D, one in each hand. It works on everything but text along a line. A line that is grabbed moves by its `at`, which shifts its points.

## update(t, moved)

`update` runs once at the start, then again each time a hand moves something. It can be left out if nothing follows anything.

- `t` has the things by ID. Read and change any of their fields; you can also add and delete things.
- `moved` has how far a hand moved each thing since the last run, by ID, and nothing for the rest. The moved thing's `at` is already where the hand has it.
- If `update` sets the `at` of a thing in the hand, the thing goes there instead. That is how to keep it on a line or circle.

Place things from where others are now, as `label` is above, rather than adding up movements. Then the scene is also right when it comes back later with the person's changes.

Helpers on `[x, y, z]` lists: `add(a, b)`, `sub(a, b)`, `scale(a, k)`, `mid(a, b)`, `length(a)`, `normalize(a)`, `dot(a, b)`, `cross(a, b)`. The rest is plain JavaScript, including `Math`. There is no page, network, timer or `console`.

## Example: move a tangent by its middle

Dragging `middle` takes both ends along; dragging an end leaves the other where it is.

```js
update(t, moved) {
  if (moved.middle) {
    t.a.at = add(t.a.at, moved.middle)
    t.b.at = add(t.b.at, moved.middle)
  }
  t.middle.at = mid(t.a.at, t.b.at)
  t.tangent.points = [t.a.at, t.b.at]
}
```

## Changing a scene

Send the whole block again with the same name. It replaces the scene where it stands. Things the person has moved stay where they put them, matched by ID, so keep the IDs. Add `reset: true` to `scene({...})` to put everything back where the block says.

## What comes back

When something has changed, the person's next message ends with where the grabbable things are now and the last script error:

````
```tuner-scene-state Lever
{"positions": {"handle": [0.12, 0.2, 0.03]}, "error": null}
```
````

An error names the line of your block, counting from the first line inside the fence: `line 12: TypeError: undefined is not an object (evaluating 'b[0]')`. A mistake in a thing names the thing: `arm: needs \`points\`, a list of [x, y, z] points`. Send the corrected block with the same name.
