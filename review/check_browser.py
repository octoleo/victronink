from playwright.sync_api import sync_playwright
from pathlib import Path
import argparse
parser=argparse.ArgumentParser(description="Optional offline browser navigation checks.")
parser.add_argument("file",nargs="?",type=Path,default=Path("victronink-review.html"))
parser.add_argument("--chromium",help="Use the specified local Chromium executable")
args=parser.parse_args()
if not __debug__:
    raise SystemExit("Run without -O so assertions are enabled.")
with sync_playwright() as driver:
    browser=driver.chromium.launch(executable_path=args.chromium,args=['--disable-dev-shm-usage','--disable-gpu','--disable-software-rasterizer'])
    for label,w,h in (('desktop',1280,900),('mobile',390,844)):
        page=browser.new_page(offline=True,viewport={'width':w,'height':h})
        page.set_default_timeout(2500)
        page.goto(args.file.resolve().as_uri())
        assert page.locator("section:visible").count()==1
        assert page.locator('section:visible svg use').first.evaluate('el=>el.getBBox().width')>0
        assert page.evaluate('document.documentElement.scrollWidth')<=w
        for target in ['board-1','board-2','board-3','board-4','board-0','board','board-5','board-6','locked','unavailable','unavailable-4','unavailable','importing','importing-3','importing','board']:
            page.locator('section:visible a[href="#'+target+'"]').last.click()
            assert page.locator('section:visible').count()==1
            assert page.locator('section:visible').get_attribute('id')==target
            assert page.evaluate('document.documentElement.scrollWidth')<=w
        print(label,'passed 16 transitions')
        page.close()
    browser.close()
