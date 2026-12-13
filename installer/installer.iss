; Windows installer for Kol HaShiurim
#ifndef MyAppVersion
  #error Pass /DMyAppVersion with the version from src/pubspec.yaml
#endif

#ifndef MyAppOutputDir
  #define MyAppOutputDir "."
#endif

[Setup]
AppName=קול השיעורים
AppVerName=קול השיעורים {#MyAppVersion}
AppVersion={#MyAppVersion}
AppPublisher=זה קל
AppPublisherURL=https://nhlocal.github.io/?utm_source=kol_hashiurim&utm_medium=installer&utm_campaign=developer_credit
AppSupportURL=https://github.com/NHLOCAL/KolHaShiurim/issues
AppUpdatesURL=https://github.com/NHLOCAL/KolHaShiurim/releases
SetupIconFile="..\src\assets\icons\app_icon.ico"
InfoBeforeFile=Readme.txt
LicenseFile=..\LICENSE
DefaultDirName={autopf}\Kol HaShiurim
DefaultGroupName=קול השיעורים
OutputDir={#MyAppOutputDir}
OutputBaseFilename=KolHaShiurimSetup
Compression=lzma
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin

[Languages]
Name: "he"; MessagesFile: "compiler:Languages\Hebrew.isl"

; The machine-wide uninstaller runs elevated and may be using another
; administrator profile. Disclose logical locations, never expand or
; delete per-user paths here. Inno skips this confirmation in silent modes.
[Messages]
he.ConfirmUninstall=להסיר את %1 ואת קיצורי הדרך שלה?%n%nנתוני המשתמש והיומנים יישארו בחשבון Windows שבו נעשה שימוש בתוכנה:%n‎%%LOCALAPPDATA%%\KolHaShiurim\data‎ (מסד הנתונים וההגדרות)%n‎%%LOCALAPPDATA%%\KolHaShiurim\waiting-room‎ (הקלטות מחדר ההמתנה)%n‎%%APPDATA%%\ze-kal\KolHaShiurim\logs‎ (יומנים)%n%nגם מסדי נתונים ישנים והקלטות מחדר ההמתנה עשויים להישאר בתיקיית Documents.%nהסרת ההתקנה אינה יכולה לוודא באיזה חשבון נשמרו הנתונים ולכן לא תמחק אותם. אם רוצים להסיר אותם ידנית, יש לעשות זאת מהחשבון שבו השתמשתם בתוכנה, אחרי גיבוי.

[Tasks]
Name: "startmenuicon"; Description: "צור קיצור דרך בתפריט ההתחלה"
Name: "desktopicon"; Description: "צור קיצור דרך על שולחן העבודה"

[Files]
Source: "..\src\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Excludes: "LICENSE,THIRD_PARTY_NOTICES.md,README.md,docs\*"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\THIRD_PARTY_NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\README.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\docs\מדריך שימוש.md"; DestDir: "{app}\docs"; Flags: ignoreversion

[Icons]
Name: "{group}\קול השיעורים"; Filename: "{app}\kol_hashiurim.exe"; WorkingDir: "{app}"; Tasks: startmenuicon
Name: "{commondesktop}\קול השיעורים"; Filename: "{app}\kol_hashiurim.exe"; WorkingDir: "{app}"; Tasks: desktopicon
Name: "{group}\קול השיעורים - העלאת שיעורים"; Filename: "{app}\kol_hashiurim_uploader.exe"; Tasks: startmenuicon
Name: "{commondesktop}\קול השיעורים - העלאת שיעורים"; Filename: "{app}\kol_hashiurim_uploader.exe"; Tasks: desktopicon
Name: "{commonstartup}\קול השיעורים"; Filename: "{app}\kol_hashiurim.exe"; WorkingDir: "{app}"; Parameters: "--silent"

[Run]
Filename: "{app}\kol_hashiurim.exe"; Description: "הפעל את קול השיעורים עכשיו"; Flags: nowait postinstall skipifsilent
