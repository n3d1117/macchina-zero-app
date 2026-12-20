# Macchina Zero

A fully native iOS client (not a web wrapper) for [macchinazero.com](https://macchinazero.com) ([source](https://github.com/antirez/macchinazero)) that tries to stay as close as possible to the website's original design, pixel art included.

It's mostly a toy project: I wanted an excuse to try out [ZeroKit](https://github.com/OskarGroth/ZeroKit) on something real. The initial goal was to scroll at a sustained 120 Hz with zero frame drops, hangs or hitches, and it does.

| Home | Thread |
| :---: | :---: |
| <img width="300" alt="Home" src="https://github.com/user-attachments/assets/f461c080-5929-48d4-b840-96427af8e526" /> | <img width="300" alt="Thread" src="https://github.com/user-attachments/assets/888dde08-017a-4491-ada0-268fdfc5ce33" /> |

## How it works

The app downloads the site's regular HTML pages and parses them with a small, efficient zero-dependencies Swift parser, which also turns posts and comments into Markdown. It's very fast: on an iPhone 15 Pro, parsing the home page takes about 0.05 ms, and a 300 KB thread with 69 comments about 0.16 ms, Markdown conversion included.

ZeroKit then draws everything you see with Metal: text, icons, avatars, even the sky in the header. Scrolling is still a plain `UIScrollView` underneath, so it feels like any other iOS app.

## Credits

This is an unofficial app, not affiliated with or endorsed by Macchina Zero. The name, design, artwork and content all belong to Macchina Zero and its respective authors.

The code is released under the [MIT license](LICENSE). [ZeroKit](ZeroKit/LICENSE) and the [artwork from the website](App/Resources/macchinazero-LICENSE.txt) are used under their own MIT licenses.
