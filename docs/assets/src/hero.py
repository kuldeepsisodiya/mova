#!/usr/bin/env python3
"""Writes the animated README header: docs/assets/hero-light.svg and hero-dark.svg.

One sentence at a time: the original appears, the seam is drawn, the translation follows.
With reduced motion switched on, the first sentence stays still."""
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent
SCENES = [
    ("Translating speech", "今天我們要去市場買一些新鮮的水果。",
     ["Today we are going to the", "market to buy some fresh fruit."], "Chinese (Traditional) to English"),
    ("Translating the screen", "次の電車は三番線から出発します。",
     ["The next train departs", "from platform three."], "Japanese to English"),
    ("Translating a chat", "주말에 같이 영화 볼래요?",
     ["Do you want to watch a movie", "together this weekend?"], "Korean to English"),
]
EACH = 4.5  # seconds per sentence
TOTAL = EACH * len(SCENES)
FONT = "system-ui, -apple-system, 'SF Pro Display', 'Segoe UI', 'PingFang TC', 'Hiragino Sans', 'Apple SD Gothic Neo', 'Noto Sans CJK TC', sans-serif"
THEMES = {"light": ("#000000", "#ffffff", "#6e6e73", "#d9d9de"), "dark": ("#ffffff", "#0d1117", "#98989f", "#30363d")}


def pct(seconds: float) -> str:
    return f"{seconds / TOTAL * 100:.2f}%"


def part(name: str, start: float, hidden: str, shown: str) -> str:
    """Comes in at `start` and leaves with the rest of its sentence."""
    leave = EACH - 0.45
    return (f"@keyframes {name} {{ 0%, {pct(start)} {{ {hidden} }} {pct(start + 0.5)}, {pct(leave)} {{ {shown} }} "
            f"{pct(EACH - 0.05)}, 100% {{ {hidden.replace('translateY(14px)', 'none').replace('scaleX(0)', 'none; opacity: 0')} }} }}")


def svg(ink: str, paper: str, quiet: str, hair: str) -> str:
    scenes = []
    for index, (state, original, translation, pair) in enumerate(SCENES):
        delay = f"animation-delay: {index * EACH:g}s"
        lines = "".join(f'<tspan x="720" dy="{0 if n == 0 else 62}">{line}</tspan>' for n, line in enumerate(translation))
        scenes.append(f'''  <g class="scene s{index}">
    <g class="a" style="{delay}">
      <circle class="dot" cx="726" cy="146" r="6"/><text class="state" x="744" y="153">{state}</text>
      <text class="original" x="720" y="222">{original}</text>
    </g>
    <rect class="b" style="{delay}" x="720" y="256" width="88" height="3"/>
    <g class="c" style="{delay}">
      <text class="translation" y="330">{lines}</text>
      <text class="pair" x="720" y="446">{pair}</text>
    </g>
  </g>''')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 560" role="img" aria-label="Mova translates what your iPhone shows and says, live.">
<style>
  text {{ font-family: {FONT}; fill: {ink}; }}
  .word {{ font-size: 104px; font-weight: 700; letter-spacing: -4.7px; }}
  .pitch {{ font-size: 30px; font-weight: 500; }}
  .facts, .pair, .state {{ font-size: 20px; fill: {quiet}; font-weight: 500; }}
  .original {{ font-size: 34px; font-weight: 500; fill: {quiet}; }}
  .translation {{ font-size: 52px; font-weight: 600; letter-spacing: -1px; }}
  .dot {{ fill: #30d158; animation: pulse 1.8s ease-in-out infinite; }}
  .a, .b, .c {{ opacity: 0; animation: {TOTAL:g}s cubic-bezier(.2, .8, .2, 1) infinite both; }}
  .a {{ animation-name: a; }}
  .b {{ animation-name: b; fill: {ink}; transform-origin: 720px 257px; }}
  .c {{ animation-name: c; }}
  {part("a", 0.0, "opacity: 0; transform: translateY(14px)", "opacity: 1; transform: none")}
  {part("b", 0.6, "opacity: 1; transform: scaleX(0)", "opacity: 1; transform: none")}
  {part("c", 0.95, "opacity: 0; transform: translateY(14px)", "opacity: 1; transform: none")}
  @keyframes pulse {{ 50% {{ opacity: .35; }} }}
  @media (prefers-reduced-motion: reduce) {{
    .a, .b, .c, .dot {{ animation: none; }}
    .s0 > * {{ opacity: 1; }}
  }}
</style>
  <rect width="1600" height="560" fill="{paper}"/>
  <svg x="96" y="142" width="92" height="92" viewBox="150 180 740 660" fill="{ink}">
    <path d="M174 494 A307 307 0 0 1 788 494 Z"/><path d="M250 530 A307 307 0 0 0 864 530 Z"/>
  </svg>
  <text class="word" x="208" y="222">mova</text>
  <rect x="202" y="195" width="262" height="6" fill="{paper}"/>
  <text class="pitch" x="96" y="306">Live translation for what your<tspan x="96" dy="40">iPhone shows and says.</tspan></text>
  <text class="facts" x="96" y="400">On your own devices. No account, no cloud.</text>
  <rect x="640" y="110" width="1" height="350" fill="{hair}"/>
{chr(10).join(scenes)}
</svg>
'''


for theme, colours in THEMES.items():
    (OUT / f"hero-{theme}.svg").write_text(svg(*colours))
