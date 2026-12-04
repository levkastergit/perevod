import ctypes
import os
import re
import tkinter as tk
import winsound
from concurrent.futures import ThreadPoolExecutor
from ctypes import wintypes
from tkinter import ttk

from engine import MARKER, TranslationError, translate

REQUEST = re.compile(r"WFT1:(\d{1,12}-\d{1,12}):(RU|EN):([^\r\n\x00]{1,4096})")


class Clipboard:
    """Only copy a translation back if the player still has that request on the clipboard."""

    def __init__(self, owner):
        self.owner = owner
        self.user = ctypes.WinDLL("user32", use_last_error=True)
        self.kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        self.user.OpenClipboard.argtypes = [wintypes.HWND]
        self.user.GetClipboardData.argtypes = [wintypes.UINT]
        self.user.GetClipboardData.restype = wintypes.HANDLE
        self.user.SetClipboardData.argtypes = [wintypes.UINT, wintypes.HANDLE]
        self.user.SetClipboardData.restype = wintypes.HANDLE
        self.user.GetClipboardSequenceNumber.restype = wintypes.DWORD
        self.kernel.GlobalAlloc.argtypes = [wintypes.UINT, ctypes.c_size_t]
        self.kernel.GlobalAlloc.restype = wintypes.HANDLE
        self.kernel.GlobalSize.argtypes = [wintypes.HANDLE]
        self.kernel.GlobalSize.restype = ctypes.c_size_t
        self.kernel.GlobalLock.argtypes = [wintypes.HANDLE]
        self.kernel.GlobalLock.restype = ctypes.c_void_p
        self.kernel.GlobalUnlock.argtypes = [wintypes.HANDLE]
        self.kernel.GlobalFree.argtypes = [wintypes.HANDLE]
        self.kernel.GlobalFree.restype = wintypes.HANDLE

    def sequence(self):
        return self.user.GetClipboardSequenceNumber()

    def read(self):
        if not self.user.OpenClipboard(self.owner):
            return None
        try:
            handle = self.user.GetClipboardData(13)  # CF_UNICODETEXT
            length = self.kernel.GlobalSize(handle) if handle else 0
            if not 12 <= length <= 32768:
                return self.sequence(), None
            ptr = self.kernel.GlobalLock(handle)
            if not ptr:
                return None
            try:
                if ctypes.wstring_at(ptr, 5) != "WFT1:":
                    return self.sequence(), None
                value = ctypes.wstring_at(ptr, length // 2).partition("\0")[0]
                return self.sequence(), REQUEST.fullmatch(value)
            finally:
                self.kernel.GlobalUnlock(handle)
        finally:
            self.user.CloseClipboard()

    def replace(self, expected, value):
        # None means temporarily busy. False means the user has copied something else.
        if not self.user.OpenClipboard(self.owner):
            return None
        handle = None
        try:
            if self.sequence() != expected:
                return False
            data = (value + "\0").encode("utf-16-le")
            handle = self.kernel.GlobalAlloc(2, len(data))
            ptr = self.kernel.GlobalLock(handle) if handle else None
            if not ptr:
                raise OSError("GlobalAlloc/GlobalLock")
            ctypes.memmove(ptr, data, len(data))
            self.kernel.GlobalUnlock(handle)
            if not self.user.EmptyClipboard() or not self.user.SetClipboardData(13, handle):
                raise OSError("SetClipboardData")
            handle = None  # Ownership transferred to Windows.
            return True
        finally:
            if handle:
                self.kernel.GlobalFree(handle)
            self.user.CloseClipboard()


class Helper:
    def __init__(self, root):
        self.root = root
        root.title("Переводчик · WoW Forever")
        root.resizable(False, False)
        area = ttk.Frame(root, padding=18)
        area.grid(sticky="nsew")
        ttk.Label(area, text="Русский ⇄ English", font=("Segoe UI", 15, "bold")).grid(sticky="w")
        ttk.Label(area, text="Откройте /tr или нажмите ссылку у сообщения в чате WoW.\n"
                  "Скопируйте запрос через Ctrl+C. После сигнала вставьте ответ через Ctrl+V.",
                  wraplength=430, justify="left").grid(sticky="w", pady=(8, 14))
        self.mode = tk.StringVar(value="local")
        for value, name in (("local", "На компьютере · офлайн"), ("deepl", "DeepL · отправлять выбранную реплику на перевод")):
            ttk.Radiobutton(area, text=name, variable=self.mode, value=value,
                            command=self.change_mode).grid(sticky="w", pady=2)
        self.key = tk.StringVar(value=os.environ.get("DEEPL_AUTH_KEY", ""))
        self.key_row = ttk.Frame(area)
        self.key_row.grid(sticky="ew", pady=(2, 4))
        ttk.Label(self.key_row, text="Ключ DeepL API").pack(side="left", padx=(0, 8))
        ttk.Entry(self.key_row, show="•", textvariable=self.key, width=35).pack(side="left")
        self.change_mode()
        self.chime = tk.BooleanVar(value=True)
        ttk.Checkbutton(area, text="Звук, когда перевод готов", variable=self.chime).grid(sticky="w", pady=4)
        ttk.Separator(area).grid(sticky="ew", pady=9)
        self.status = tk.StringVar(value="Ожидаю сообщение из игры.")
        ttk.Label(area, textvariable=self.status, wraplength=430, justify="left").grid(sticky="w")
        root.update_idletasks()
        self.clip = Clipboard(root.winfo_id())
        self.seen = self.clip.sequence()
        self.worker = ThreadPoolExecutor(1)
        self.future = None
        self.response = None
        root.protocol("WM_DELETE_WINDOW", self.close)
        root.after(100, self.tick)

    def change_mode(self):
        if self.mode.get() == "deepl":
            self.key_row.grid()
        else:
            self.key_row.grid_remove()

    def tick(self):
        try:
            if self.future is not None and self.future.done():
                try:
                    value = self.future.result()
                    state = "OK"
                except TranslationError as error:
                    value, state = str(error), "ERR"
                except Exception:
                    value, state = "Не удалось запустить перевод. Проверьте папку models рядом с помощником.", "ERR"
                self.response = (f"WFT1-{state}:{self.token}:{value}", value)
                self.future = None
            if self.response is not None:
                data, preview = self.response
                result = self.clip.replace(self.seen, data)
                if result is None:
                    return
                if result:
                    self.status.set(MARKER.sub("〈ссылка〉", preview) + "\nВставьте ответ в игре через Ctrl+V.")
                    if self.chime.get():
                        winsound.MessageBeep()
                else:
                    self.status.set("Буфер обмена изменился. Для нового перевода скопируйте запрос в игре.")
                self.response = None
            if self.future is None and self.clip.sequence() != self.seen:
                item = self.clip.read()
                if item is not None:
                    self.seen, request = item
                    if request:
                        self.token, lang, message = request.groups()
                        self.status.set("Перевожу на " + ("русский…" if lang == "RU" else "английский…"))
                        self.future = self.worker.submit(translate, message, lang, self.mode.get() == "deepl",
                                                         self.key.get().strip())
        except OSError:
            self.status.set("Буфер обмена недоступен. Повторите копирование в игре.")
            self.response = None
        finally:
            self.root.after(140, self.tick)

    def close(self):
        self.worker.shutdown(wait=False, cancel_futures=True)
        self.root.destroy()


if __name__ == "__main__":
    window = tk.Tk()
    Helper(window)
    window.mainloop()
