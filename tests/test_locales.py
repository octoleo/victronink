"""Check the shipped language catalogs and exercise both X4 input modes offline."""
import json
import re
import unittest

from oauth_flow import CABIN, CACHE, CODE, HOME, LOGIN, ORIGIN, SESSION, VIC, OAuthBase
from reader_host import ROOT


LOCALES = ("en", "zh", "zh-TW", "ja", "de", "fr", "es", "it", "nl", "ru", "sv")
LANG = ROOT / "reader/lang"
TITLES = ("Display name", "Solar capacity (kW)", "Grid scale (kW)", "AC load scale (kW)")
CARDS = ("SOLAR", "BATTERY", "GRID", "CONSUMPTION")


def catalog(locale):
    lines = (LANG / f"{locale}.tsv").read_text(encoding="utf-8").splitlines()
    return [line.split("\t") for line in lines]


class CatalogTests(unittest.TestCase):
    def test_packaged_languages(self):
        self.assertEqual({path.stem for path in LANG.glob("*.tsv")}, set(LOCALES))
        manifest = json.loads((ROOT / "reader/manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(set(manifest["display_names"]), set(LOCALES))

    def test_complete_catalogs(self):
        base = dict(catalog("en"))
        self.assertIn("{minutes} min ago", base)
        for locale in LOCALES:
            with self.subTest(locale=locale):
                rows = catalog(locale)
                messages = dict(rows)
                self.assertEqual([key for key, _ in rows], list(base))
                if locale != "en":
                    for key in ("Show QR code", "Change installation", "Settings", "Refresh incomplete", "Sign out"):
                        self.assertNotEqual(messages[key], base[key], key)
                for key, value in rows:
                    self.assertTrue(value and value.strip() == value, key)
                    self.assertEqual(sorted(re.findall(r"{\w+}", value)),
                                     sorted(re.findall(r"{\w+}", base[key])), key)
                    if key in TITLES:
                        # XTApp TextInputOpts.title has a 64-byte UTF-8 limit.
                        self.assertLessEqual(len(value.encode("utf-8")), 64, key)


class LocaleFlows(OAuthBase):
    def activate(self, x, y, *keys):
        if self.g.touch:
            self.tap(x, y)
        else:
            for key in keys:
                self.key(key)

    def pair(self):
        # Use the on-screen button on the Pro, even for the synthetic approval.
        self.activate(200, 520, "ok")
        return json.loads(self.req(ORIGIN + "/pair").body)

    def translated(self, *keys):
        for key in keys:
            self.assertIn(self.messages[key], self.labels, key)

    def sign_in(self):
        self.translated("Connect your installation", "Show QR code", "Approve read-only access")
        self.scan()
        self.assertEqual(self.g.qr, ORIGIN + "/p/" + SESSION)
        self.translated("Scan with your phone", "Check this code on your phone.", "Cancel")
        self.expects("001 234", self.messages["Minutes left"])
        self.poll()
        self.respond({"code": CODE})
        self.check_exchange()
        # A site named after an interface key must keep its actual VRM name.
        self.sites([dict(HOME, name="Grid"), CABIN])
        self.translated("Choose installation", "Installation", "VRM ID")
        self.expects("Grid", CABIN["name"])
        self.activate(135, 220, "down", "ok")
        self.readings(
            CABIN, battery_state="charging", system_state="EXT. CONTROL", inverter_charger_state="Inverting",
            attributes=[
                {"device": "System overview", "code": "i1", "value": "0 W"},
                {"device": "System overview", "code": "o1", "value": "2.40 kW"},
            ],
        )

    def details_and_settings(self):
        self.translated(*CARDS, "Charging", "EXPORTING", "TODAY", "Consumed", "Details", "Settings")
        self.expects(self.messages["Ext. control"])
        self.activate(80, 195, "ok")
        self.translated("SOLAR", "Total PV power", "Dashboard")
        self.activate(360, 740, "right", "ok")
        self.translated("BATTERY", "State of charge", "State", "Charging")
        self.activate(360, 740, "ok")
        self.translated("GRID", "Positive imports, negative exports")
        self.activate(360, 740, "ok")
        self.translated("CONSUMPTION", "AC loads", "Essential", "Non-Essential")
        self.expects("0.00 kW", "2.40 kW")
        self.activate(360, 740, "ok")
        self.translated("Details", "Latest report", "Totals", "Ext. control", "Inverting")
        self.activate(120, 740, "back")
        self.activate(355, 740, "right", "ok")
        self.translated("Settings", "Change installation", "Use as sleep screen", "Refresh VRM", "Sign out")
        for i, title in enumerate(TITLES):
            steps = ("down", "down") if i == 0 else ("down",)
            self.activate(100, 255 + 67 * i, *steps, "ok")
            self.assertEqual(self.g.prompt.title, self.messages[title])
        self.activate(100, 590, "down", "down", "ok")
        self.translated("Sign out on this reader?", "Cancel", "Sign out")
        self.activate(110, 690, "ok")
        self.translated("Settings")

    def sign_out(self):
        self.activate(355, 740, "right", "down", "down", "ok")
        self.activate(100, 590, "up", "up", "up", "ok")
        self.translated("Sign out on this reader?")
        self.activate(345, 695, "right", "ok")
        self.req(VIC + "/revoke")
        self.respond("", 200)
        self.translated("Show QR code")
        self.assertNotIn(LOGIN, self.files)
        self.assertNotIn(CACHE, self.files)

    def test_x4_pro_and_classic(self):
        for locale in LOCALES:
            self.messages = dict(catalog(locale))
            for touch in (True, False):
                with self.subTest(locale=locale, touch=touch):
                    self.files.clear()
                    self.start(locale=locale, touch=touch)
                    self.sign_in()
                    self.details_and_settings()
                    self.start(locale=locale, touch=touch, lock=True, net=False, epoch=self.epoch + 90)
                    self.translated(*CARDS, "TODAY", "Charging")
                    self.expects(CABIN["name"], "42.6 kWh", self.messages["Totals"] + " · 12:35",
                                 self.messages["Ext. control"] + " · " + self.messages["Charging"])
                    self.assertNotIn(self.messages["Reader offline"], self.labels)
                    for key in ("Details", "Settings"):
                        self.assertNotIn(self.messages[key], self.labels)
                    self.assertIsNone(self.g.job)
                    self.start(locale=locale, touch=touch, epoch=self.epoch + 95)
                    self.rpc("initialize")
                    self.readings(CABIN)
                    self.sign_out()

    def test_language_changes_keep_login_and_installation(self):
        self.paired()
        saved = (self.files[LOGIN], self.files[CACHE])
        for locale in LOCALES:
            with self.subTest(locale=locale):
                self.start(locale=locale, epoch=self.epoch + 10)
                self.messages = dict(catalog(locale))
                self.translated("SOLAR", "Settings")
                self.expects(HOME["name"], "42.6 kWh")
                self.assertIsNone(self.g.job)
                self.assertEqual((self.files[LOGIN], self.files[CACHE]), saved)
        self.g.advance(60)
        self.rpc("initialize")
        self.readings(HOME)

    def test_unknown_language_uses_english(self):
        self.start(locale="ko")
        self.expects("Show QR code", "Settings")
        self.paired()
        self.expects("SOLAR", "TODAY", "Details")

    def test_decimal_comma_in_settings(self):
        self.paired()
        self.start(locale="fr", epoch=self.epoch + 10)
        self.messages = dict(catalog("fr"))
        self.tap(355, 740)
        self.g.answer = " 12,5 "
        self.tap(120, 320)
        self.assertEqual(json.loads(self.files["vrm-display.json"])["solar"], 12.5)
        for invalid in ("1,2,3", "1.2,3", "0,01"):
            self.g.answer = invalid
            self.tap(120, 320)
            self.translated("Enter 0.1 to 9999 kW")
            self.assertEqual(json.loads(self.files["vrm-display.json"])["solar"], 12.5)
        self.start(locale="en", epoch=self.epoch + 20)
        self.tap(355, 740)
        self.expects("12.5 kW")


if __name__ == "__main__":
    unittest.main()
