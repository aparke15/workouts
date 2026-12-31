"""Turns off iOS services the app doesn't use, and iOS's noisiest logs, so that a simulator fits on a small Mac.

A new simulator starts widgets, Siri, iCloud, Photos and many more. On GitHub's Macs (3 cores, 7 GB)
that work alone kept the machine overloaded for ten minutes or longer, and tests took several times as long.

The list comes from simslim (https://github.com/MobAI-App/simslim, MIT license), which also explains
each service. Left on because the app or its tests need them: local notifications, sound, web pages, and
the search and iCloud Drive services behind the Files picker. If the app starts to use one of the
features below, such as HealthKit or widgets, take its services off this list.

During a UI test iOS writes over 2,000 log lines a second about the app, most of them for XCTest and
UserDefaults. Without the logs below, the same three tests took 59 seconds instead of 77. The app's own
logs stay on.
"""
from pathlib import Path
import plistlib
import subprocess

OFF = {
    "Widgets and wallpaper": "PosterBoard chronod liveactivitiesd navd",
    "App Store, purchases and remote notifications": """
        amsaccountsd amsengagementd amsondevicestoraged appstorecomponentsd appstored apsd assetsubscriptiond financed
        itunescloudd itunesstored musicd passd storekitd videosubscriptionsd""",
    "Siri, speech and Apple Intelligence": """
        assistant_cdmd assistant_service corespeechd generativeexperiencesd intelligencecontextd intelligenceflowd
        intelligenceplatformd intelligencetasksd knowledgeconstructiond mlhostd mlruntimed modelcatalogd modelmanagerd
        naturallanguaged parsec-fbf parsecd proactiveeventtrackerd siriactionsd siriinferenced siriknowledged sirittsd
        speechmodeltrainingd suggestd textunderstandingd voicebankingd voiced""",
    "iCloud and Apple Account": """
        SecureBackupDaemon akd appleaccountd appleaccounttransparencyd appleidsetupd cdpd
        ckdiscretionaryd cloudd cloudphotod cloudsettingssyncagent communicationtrustd icloudmailagent
        icloudsubscriptionoptimizerd protectedcloudstorage.protectedcloudkeysyncing sosd syncdefaultsd""",
    "Mail, Calendar and Contacts": """
        calaccessd contacts.postersyncd contactsd dataaccess.dataaccessd email.maild exchangesyncd peopled remindd""",
    "Family Sharing and Screen Time": """
        FamilyControlsAgent ScreenTimeAgent ScreenTimeSettingsAgent UsageTrackingAgent askpermissiond asktod
        familycircled familynotification""",
    "Health, Home and Fitness": """
        activityawardsd activitysharingd finhealthd fitcore fitcore.session fitnesscoachingd fitnessintelligenced
        healthappd healthcontentd healthd healtheventsd healthrecordsd homed homeeventsd""",
    "Photos": """
        assetsd assetsd.nebulad mediaanalysisd mediaanalysisd.service medialibraryd mediastream.mstreamd photoanalysisd
        photosface""",
    "News, Weather, Maps and games": """
        GameController.gamecontrollerd Maps.geocorrectiond Maps.mapspushd Maps.mapssyncd
        gamesaved jetpackassetd maps.destinationd newsd tipsd weatherd""",
    "Messages and FaceTime": """
        facetimemessagestored identityservicesd ids_simd imautomatichistorydeletionagent imcore.imtransferagent
        telephonyutilities.callservicesd""",
    "Nearby devices": """
        announced avatarsd carkitd companiond findmy.findmylocated rapportd sociallayerd stickersd tvremoted wcd""",
    "Ads and diagnostics": """
        ap.adprivacyd ap.promotedcontentd devicecheckd diagnosticextensionsd feedbackd followupd geoanalyticsd
        purplebuddy.budd rtcreportingd securityuploadd triald""",
    "Wallet, App Clips and downloads": """
        ClipServices.clipserviced RemoteManagementAgent StatusKitAgent accessibility.axassetsd businessservicesd coreidvd
        countryd deviceaccessd ind linkd managedassetsd managedconfiguration.passcodenagd merchantd mobileassetd
        remotemanagementd replicatord storagedatad""",
}
SERVICES = {"com.apple." + name for names in OFF.values() for name in names.split()}
LOGS = """Accessibility BackBoard CFBundle FrontBoard TextInputUI UIKit defaults dt.xctest locationd.Position network
    runningboard siri xpc xpc.transaction""".split()


def turn_off(udid, root=Path("/private/var/tmp")):
    """Call this before the simulator's first boot. iOS reads the file when it starts."""
    folder = root / f"com.apple.CoreSimulator.SimDevice.{udid}"
    folder.mkdir(mode=0o700, exist_ok=True)
    (folder / "disabled.plist").write_bytes(plistlib.dumps(dict.fromkeys(sorted(SERVICES), True)))


def turn_off_logs(udid):
    """Call this after the boot. It lasts until the simulator stops."""
    settings = [subprocess.Popen(["xcrun", "simctl", "spawn", udid, "log", "config", "--subsystem", "com.apple." + name,
                                  "--mode", "level:off,persist:off"]) for name in LOGS]
    for setting in settings:
        setting.wait()


def report(udid):
    """Apple doesn't document the file that turn_off writes, so look whether it still works."""
    rows = subprocess.check_output(["xcrun", "simctl", "spawn", udid, "launchctl", "list"], text=True).splitlines()
    # Process ID, last exit code, label. A service that isn't running has no process ID.
    running = {row.split("\t")[-1] for row in rows if row[:1].isdigit()}
    print(f"{len(running)} iOS services are running without the {len(SERVICES)} in slim.py")
    if SERVICES & running:
        print("::warning title=Slow simulator::Some services in slim.py still run:", ", ".join(sorted(SERVICES & running)))
