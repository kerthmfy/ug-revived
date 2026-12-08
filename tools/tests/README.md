# Tests

`tests.m` holds the checks. `run.sh` builds them with the tweak's own code and
runs them on the Mac:

```sh
tools/tests/run.sh
```

`extract.py` takes the pure functions and constants from `tweak/src` exactly as
they are and puts them in front of `tests.m`, so a test can never pass against
a copy that has drifted: a rename or a changed signature stops the build.
`build/` is generated, and never committed.

What is covered:

- XML generation, and a tab's page: attributes, escaping, CDATA, chord marks
- HTML entity decoding: named, numeric, unknown, a bare ampersand
- XML escaping and CDATA: `& < > "`, control characters, `]]>`
- Search response parsing: the app's query string, and UG's results as rows
- Chord diagrams: UG's applicature, a shape that doesn't fit, the base fret
- Chord transposition: pitch names, suffixes, bass notes, octaves, the route
- Cache expiration and corruption: both windows, damaged pages, ids
- Request cancellation and concurrency: the newest query wins, the fetch
  queue runs one job at a time, the HTTP lock is recursive and exclusive

Every song, artist and chord shape in the tests is made up: no tab or lyric
content is committed.

What these tests cannot reach is the app itself: its screens, the rail, the
reading view, the network. Those are checked on the device with the debug
build, where `tweak/ugtest.sh` runs `selfcheck`, `shell`, `cache`, `stress`
and the rest, and every answer lands in the probe log.
