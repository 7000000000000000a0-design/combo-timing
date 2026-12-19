# combo-timing

Matcha scripts for the key prompt panel (a small vertical box listing keys such as X / Z / C with a draining time bar).

- `combo_recorder.lua` - records every panel, the bar's size (60/s) and your key presses to `combo_record_log.txt`. Never presses anything. Stop: `_G.ComboRecRunId = "stop"`
- `combo_auto.lua` - presses the panel's keys in order, waiting for each to be taken. Log: `combo_auto_log.txt`. Stop: `_G.ComboAutoRunId = "stop"`
