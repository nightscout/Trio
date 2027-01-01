# Notice

Trio — an open source automated insulin delivery (OS-AID) system for iOS.

Copyright (C) 2023-2026 the respective Trio contributors. Copyright in
individual contributions remains with their respective copyright holders unless
expressly assigned. Third-party and upstream copyright notices remain
applicable.

Trio is free software: you can redistribute it and/or modify it under the terms
of the GNU Affero General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version. See [`LICENSE.txt`](LICENSE.txt) for the full text.

Trio is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU Affero General Public License for more details.

## Prior license

Trio's lineage runs back to [FreeAPS X](https://github.com/ivalkou/freeaps),
which was released under the MIT license. Its original author stopped
contributing in 2022, and Trio has been developed as an independent project by
its contributors since 2023. The MIT notice below
is reproduced because the MIT license requires it to travel with any code still
inherited from that lineage; it is a historical record, not a statement about
who maintains Trio today.

Trio as distributed from this point on is licensed under the AGPL-3.0-or-later.

```
MIT License

Copyright (c) 2021 Ivan Valkou

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Bundled and third-party components

The pump drivers, CGM drivers, service integrations and algorithm packages that
Trio builds against are separate projects, included as git submodules, and are
**not** covered by Trio's license. Each keeps the license in its own repository
(MIT for the LoopKit-derived kits, BSD 2-Clause for TidepoolService, and so on).
Please read the license in each submodule before redistributing.

Bundled alarm sounds, voice alerts and other media are covered by
[`ACKNOWLEDGEMENTS.md`](ACKNOWLEDGEMENTS.md).

## Trademarks

Dexcom, Medtronic, MiniMed, Omnipod, Insulet, Abbott, FreeStyle Libre,
Accu-Chek, Roche, Eversense, Senseonics, Dana, SOOIL, Medtrum, Nano, Syai,
Tandem, Mobi, RileyLink, OrangeLink, MiaoMiao, Bubble, Garmin, Apple,
Tidepool and all other product and company names used in this project are
trademarks of their respective owners. They are used only to describe which
hardware a driver speaks to. Their use does not imply any affiliation with, sponsorship by, or
endorsement from those companies. See the "No affiliation or endorsement"
section of [`README.md`](README.md).
