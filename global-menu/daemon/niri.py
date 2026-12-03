#!/usr/bin/env python3
"""Focus the remembered application window through Niri's IPC CLI."""

import json
import subprocess


class NiriFocus(object):

    def __init__(self, log=None, run=subprocess.run):
        self._log = log or (lambda message: None)
        self._run = run
        self.window_id = None
        self.app_id = None

    def remember_focused_window(self, app_id):
        if not app_id:
            return False
        try:
            result = self._run(
                    ['niri', 'msg', '--json', 'focused-window'],
                    capture_output=True, text=True, timeout=1, check=True)
            window = json.loads(result.stdout)
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            self._log('could not query Niri focused window: %s' % exc)
            return False

        if not isinstance(window, dict) or window.get('app_id') != app_id:
            return False
        window_id = window.get('id')
        if not isinstance(window_id, int) or isinstance(window_id, bool):
            self._log('Niri focused window has no valid id')
            return False
        self.window_id = window_id
        self.app_id = app_id
        return True

    def focus_remembered_window(self, app_id=None):
        if self.window_id is None:
            self._log('no remembered Niri window to focus')
            return False
        if app_id and self.app_id != app_id:
            self._log('remembered Niri window does not match app %s' % app_id)
            return False
        try:
            self._run(
                    ['niri', 'msg', 'action', 'focus-window',
                     '--id', str(self.window_id)],
                    capture_output=True, text=True, timeout=1, check=True)
        except (OSError, subprocess.SubprocessError) as exc:
            self._log('could not focus Niri window %s: %s'
                      % (self.window_id, exc))
            return False
        return True
