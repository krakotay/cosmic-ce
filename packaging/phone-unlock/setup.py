#!/usr/bin/python3
# SPDX-License-Identifier: GPL-3.0-or-later

import base64
import hashlib
import json
import locale
import os
from pathlib import Path
import subprocess
import time


HELPER = "/usr/libexec/cosmic-phone-unlock-enrollment"
RUSSIAN = (locale.getlocale()[0] or "").startswith("ru")
ZBASE32 = str.maketrans("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567", "ybndrfg8ejkmcpqxot1uwisza345h769")


def tr(english, russian):
    return russian if RUSSIAN else english


def dialog(*arguments):
    result = subprocess.run(
        ["zenity", "--title", tr("Phone Unlock", "Разблокировка телефоном"), *arguments],
        capture_output=True,
        text=True,
    )
    return result.stdout.strip() if result.returncode == 0 else None


def choose(text, column, rows):
    return dialog(
        "--list", "--width=540", "--height=280", "--text", text, "--hide-column=1",
        "--print-column=1", "--column=ID", "--column", column, "--", *rows,
    )


def authorize(operation, payload=""):
    result = subprocess.run(
        ["/usr/bin/pkexec", "--disable-internal-agent", HELPER, operation],
        input=payload,
        text=True,
        capture_output=True,
    )
    if result.returncode == 126:
        return False
    result.check_returncode()
    return True


def request_enrollment(phone_id):
    title = tr("Phone Unlock", "Разблокировка телефоном")
    instruction = tr(
        "Open NectarLink on your phone and confirm the request with your fingerprint.",
        "Откройте NectarLink на телефоне и подтвердите запрос отпечатком пальца.",
    )
    with subprocess.Popen(
        ["zenity", "--progress", "--pulsate", "--auto-close", "--title", title, "--text", instruction],
        stdin=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
    ) as progress:
        with subprocess.Popen(
            ["nectarlink-desktop", "--linux-unlock-enroll", phone_id],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        ) as request:
            deadline = time.monotonic() + 125
            while request.poll() is None:
                if progress.poll() is not None:
                    request.terminate()
                    return None
                if time.monotonic() >= deadline:
                    request.kill()
                    raise TimeoutError
                time.sleep(0.1)
            if progress.poll() is not None:
                return None
            progress.communicate("100\n")
            if progress.returncode != 0:
                return None
            output, _ = request.communicate()
            if request.returncode != 0:
                raise RuntimeError("NectarLink rejected the enrollment")
            return json.loads(output)


def main():
    uid = os.getuid()
    if Path(f"/etc/nectarlink/phone-unlock/{uid}.json").is_file():
        action = choose(
            tr("A phone is already registered for this account.", "Для этого аккаунта уже зарегистрирован телефон."),
            tr("Action", "Действие"),
            ["replace", tr("Replace phone", "Заменить телефон"), "revoke", tr("Remove phone", "Удалить телефон")],
        )
        if action == "revoke":
            if authorize("revoke"):
                dialog("--info", "--text", tr("Phone removed.", "Телефон удалён."))
            return
        if action != "replace":
            return

    answer = subprocess.run(
        ["nectarlink-desktop", "--linux-unlock-devices"],
        capture_output=True, text=True, check=True, timeout=6,
    )
    phones = json.loads(answer.stdout)["devices"]
    if not phones:
        dialog("--info", "--text", tr("Pair a phone in NectarLink first.", "Сначала сопрягите телефон в NectarLink."))
        return

    phone_id = choose(
        tr("Enable phone unlock for this device in NectarLink on both the PC and the phone.",
           "Включите разрешение на разблокировку в NectarLink на ПК и телефоне."),
        tr("Phone", "Телефон"),
        [value for phone in phones for value in (phone["id"], " ".join(phone["name"].split()))],
    )
    if phone_id not in {phone["id"] for phone in phones}:
        return

    enrollment = request_enrollment(phone_id)
    if enrollment is None:
        return
    enrolled_phone = base64.b32encode(bytes(enrollment["phone"])).decode().rstrip("=").translate(ZBASE32)
    if enrollment["uid"] != uid or enrolled_phone != phone_id:
        raise ValueError("the enrollment does not match the selected phone and account")

    expected = hashlib.sha256(bytes(enrollment["public_key"])).hexdigest()
    groups = " ".join(expected[index:index + 8] for index in range(0, len(expected), 8))
    while True:
        fingerprint = dialog(
            "--entry", "--width=540", "--text",
            tr("Compare the key fingerprint below with the one in NectarLink. Enter the fingerprint from your phone.",
               "Сравните отпечаток ключа ниже с тем, что показан в NectarLink. Введите отпечаток с телефона.")
            + "\n\n" + groups,
        )
        if fingerprint is None:
            return
        fingerprint = "".join(fingerprint.split()).lower()
        if fingerprint == expected:
            break
        dialog("--error", "--text", tr("The key fingerprints do not match.", "Отпечатки ключа не совпадают."))
    if authorize("enroll", fingerprint + "\n" + json.dumps(enrollment)):
        dialog("--info", "--text", tr(
            "Phone registered. With a compatible COSMIC Greeter, select Unlock with phone on the lock screen.",
            "Телефон зарегистрирован. В совместимой версии COSMIC Greeter на экране блокировки появится кнопка «Разблокировать телефоном».",
        ))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError) as error:
        if isinstance(error, subprocess.CalledProcessError) and error.cmd[0] == "/usr/bin/pkexec":
            message = tr(
                "Could not save the change. Check the key fingerprint and approve the system prompt.",
                "Не удалось сохранить изменение. Проверьте отпечаток ключа и подтвердите системный запрос.",
            )
        else:
            message = tr(
                "Could not set up phone unlock. Restart NectarLink and check the connection and permissions on both devices.",
                "Не удалось настроить разблокировку. Перезапустите NectarLink и проверьте связь и разрешения на обоих устройствах.",
            )
        dialog("--error", "--text", message)
