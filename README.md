# Refine

*[English version](README.en.md)*

Refine est une app iOS et macOS qui améliore et restaure la qualité de la musique de vos fichiers audio. Faite avec SwiftUI ❤️

## Ce que fait l'app

- **Analyse du spectre** : détecte la coupure laissée par l'encodeur (≈ 16–17 kHz à 128 kbps), estime le débit d'origine, repère les « faux lossless » (FLAC/WAV issus d'un MP3) et mesure la largeur stéréo.
- **Diagnostic du master** : sonie et true peak (ITU-R BS.1770 / EBU R 128), punch (crête/RMS), et équilibre tonal comparé à la moyenne de masters actuels (sourd, chargé en grave, maigre…).
- **Moteur de restauration**, 100 % sur l'appareil (aucune donnée envoyée, aucun compte) :
  - **IA Apollo** (par défaut) : réseau de neurones [Apollo](https://github.com/JusperLee/Apollo) entraîné à restaurer
    les MP3 (24–128 kbps), converti en Core ML et exécuté sur le GPU. Reconstruit les aigus et corrige les artefacts
    de compression sur tout le spectre ; « Renforcer les aigus recréés » les ramène au niveau que prédit la pente du
    spectre. Voir `Tools/ConvertApollo` et `THIRD_PARTY_NOTICES.md` (CC BY-SA 4.0).
  - **Traitement du signal** (Accelerate/vDSP), instantané : comblement des trous spectraux, reconstruction des aigus
    par réplication de bande.
  - **Sans reconstruction** : le spectre d'origine est gardé, seules les étapes ci-dessous s'appliquent.
- **Réparations**, seulement là où le défaut est présent : saturation (crêtes écrêtées redessinées), pré-écho (le
  souffle que le MP3 étale juste avant les percussions), image stéréo resserrée dans les aigus par l'encodeur.
- **Mix**, sans séparer les instruments :
  - **Voix** : curseur de −6 à +6 dB sur ce qui est au centre de l'image, là où la voix est mixée ;
  - **Sifflantes et duretés** (à activer à l'écoute) : de-esser et contrôle dynamique des médiums, qui ne visent que les pics extrêmes ;
  - **Grave en mono** : basse et grosse caisse au centre sous 120 Hz.
- **Master**, seulement pour les défauts détectés (un bon master ressort tel quel) :
  - **Équilibre tonal** : redonne de la clarté à un son sourd, allège un grave ou un bas-médium en excès ;
  - **Punch** : rend sa dynamique à un master écrasé par le limiteur (transient shaper sur trois bandes) ;
  - **Volume et crêtes** : remonte un master trop faible vers −14 LUFS, avec un limiteur true peak à −1 dBTP.
- **Intensité** (Subtil, Équilibré, Intense) : dose les corrections automatiques ; « Équilibré » corrige ce que les
  mesures justifient.
- **Réglages mémorisés** : un nouveau morceau reprend les derniers réglages utilisés ; un morceau restauré garde les siens.
- **File d'attente** : « Tout restaurer », dans la bibliothèque, restaure l'un après l'autre les morceaux qui n'ont pas encore de version restaurée ; on peut en annuler un, ou tous. Sur iPhone et iPad, l'écran reste allumé jusqu'au dernier : en s'éteignant, il priverait Refine du GPU.
- **Export** 16 bits / 44,1 kHz avec dither TPDF : ALAC, WAV, ou AAC 256 kbps (le format d'Apple Music et des AirPods), avec le titre, l'artiste, la pochette et l'album du fichier d'origine.
- **Comparaison** : spectrogramme avant/après avec séparateur glissable, écoute A/B synchronisée sans coupure et à volume égal, pour que la version la plus forte ne paraisse pas meilleure à tort. La lecture passe par `AVPlayer` : sur iPhone, avec des AirPods, l'audio spatial (stéréo spatialisée, suivi de la tête) se règle depuis le centre de contrôle, et le morceau apparaît dans « À l'écoute » et sur l'écran verrouillé ; sur Mac, il apparaît dans le centre de contrôle et les touches de lecture du clavier le pilotent.
- **Retirer la voix** : dans le lecteur, le bouton micro efface la voix pendant l'écoute, comme le karaoké d'Apple Music, et un curseur choisit la part à garder ; le résultat s'exporte. La voix est isolée sur l'appareil par le modèle d'Apple (`AUSoundIsolation`), puis soustraite du morceau.
- **Version Mac** : même app, même code (une cible multiplateforme), fenêtre native, glisser-déposer et double-clic d'un fichier audio dans le Finder, raccourci ⌘, pour les Réglages, « Enregistrer » qui passe par le panneau de sauvegarde du Mac. Les activités en direct et le choix de l'icône restent propres à l'iPhone.
- **Activité en direct** : pendant une restauration, l'écran verrouillé et la Dynamic Island montrent le vinyle du morceau et un spectre qui s'allume des graves jusqu'aux aigus reconstruits. Hors de l'app, Refine continue sur le processeur, car iOS réserve le GPU à l'app au premier plan ; si iOS l'interrompt, l'activité passe « En pause » et la restauration reprend où elle en était au retour dans l'app (extension `RefineWidgets`, données partagées dans `RefineShared`).

> Les données supprimées par la compression ne peuvent pas être récupérées à l'identique : Refine les reconstruit de façon plausible. D'autres moteurs peuvent être ajoutés derrière le protocole `RestorationEngine` ; un modèle spectral se branche via `SpectralModel` et `SpectralBlockProcessor`.

## Développement

Xcode 27, iOS 27, macOS 26. La cible `Refine` est multiplateforme (pas de Mac Catalyst) : le même code construit l'app iPhone/iPad et l'app Mac, avec des `#if os(iOS)` / `#if os(macOS)` là où une API n'existe que d'un côté (session audio, activité en direct, icône alternative, barres d'outils). L'extension `RefineWidgets` reste iOS uniquement. Le projet utilise des dossiers synchronisés : tout fichier ajouté sous `Refine/` ou `RefineTests/` est compilé automatiquement.

```bash
xcodebuild -project Refine.xcodeproj -scheme Refine -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
xcodebuild -project Refine.xcodeproj -scheme Refine -destination 'platform=macOS' test
```

L'icône est un document Icon Composer (`Refine/AppIcon.icon`) dont le fond est un vrai spectrogramme, généré par `Tools/IconSpectrogram`. L'ancienne icône reste proposée dans les Réglages de l'app (icône alternative `AppIconClassic`).

Les aperçus du sélecteur d'icône sont les exports iOS 27 d'`AppIcon.icon` et d'`AppIconClassic.icon` : `ictool <document>.icon --export-image --platform iOS --rendition Default|Dark --width 360 --height 360 --scale 1 --design-generation 27` (`ictool` est dans `Icon Composer.app`). Les pages À propos, Commentaires et Soutenir Refine viennent du paquet `Atom-Shared`, dont l'icône Refine reprend cet export.

Les textes de l'app et du widget vivent dans deux String Catalogs (`Refine/Resources/Localizable.xcstrings`, `RefineWidgets/Localizable.xcstrings`) : le français est la langue source, l'anglais la traduction.

## Publier une version

Deux workflows, dans l'onglet Actions de GitHub, sans numéro à saisir :

- **TestFlight** : Xcode Cloud compile l'app iPhone, iPad et Mac, et GitHub la remet aux testeurs internes, ou aussi aux externes.
- **Release**, depuis `main` : la même chose pour les testeurs internes, les versions iOS et macOS prêtes à soumettre dans App Store Connect, puis une release GitHub avec l'IPA Ad Hoc et l'app Mac notarisée.

La version suit le dernier tag `v*` ; celle du projet ne sert qu'aux compilations locales. Les étapes sont communes à toutes les apps : elles sont dans [Atom-Shared](https://github.com/atomtoto/Atom-Shared#releases), avec la mise en place.
