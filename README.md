# Sauvilo — version de travail 1.0.8

Application macOS de sauvegarde et de restauration, en français et en anglais, à partir de macOS 15. La langue se change dans **Réglages**. Sauvilo suit les couleurs et l’apparence du système et active Liquid Glass avec un compilateur et un SDK compatibles. Les panneaux suivent la largeur de la fenêtre et les chemins longs sont abrégés avec leur texte complet au survol.

## Périmètre et validation

Cette version conserve le **socle 1.0** et ajoute les connecteurs natifs Rappels, Notes et Mail, les signets Safari sur fichier autorisé et des assistants d’export par catégorie. Les connecteurs anticipés et le chiffrement déjà présents restent disponibles, avec les limites précisées ci-dessous. « Implémenté » décrit le code livré ; la compatibilité avec chaque bibliothèque, compte et fournisseur nécessite sa propre vérification.

| Fonction du socle 1.0 | Comportement livré et vérification |
| --- | --- |
| Photos | Originaux, rendus retouchés accessibles, ressources d’ajustement, composants photo/vidéo des Live Photos, favoris, dates et lieux. Albums, ordre des éléments et dossiers sont décrits dans les métadonnées. Le navigateur et la restauration filtrent par album ou période de création. Tests synthétiques de staging et d’identité ; fidélité d’une photothèque réelle à confirmer dans le rapport du Mac. |
| Identité des photos | UUID Sauvilo persistant, alias PhotoKit/iCloud contextualisés, registre atomique et identité dans les métadonnées archivées. Une correspondance ambiguë est signalée. |
| Contacts et calendriers | vCard et ICS, choix explicite du ou des comptes. L’ICS conserve les maîtres de séries et exceptions exposés, sans fenêtre globale arbitraire, via lecture de Calendrier et EventKit. Rapport des champs et alarmes omis. Tests de sérialisation des récurrences, fuseaux, exceptions et repli UTF-8. |
| Rappels | Comptes et listes EventKit autorisés, rappels terminés inclus ; JSON des champs publics et projection ICS VTODO, dates, échéances, alarmes et récurrences exposées. Fonctions privées de Rappels explicitement exclues. Tests synthétiques. |
| Notes | Lecture des comptes et dossiers autorisés via le dictionnaire de scripting public de Notes. Corps HTML et texte, dates, identités, liens CID et pièces jointes réellement exportables. Aperçu HTML hors ligne sécurisé ; erreurs par note verrouillée ou pièce jointe inaccessible. Tests sur lecteur synthétique et compilation des scripts uniquement. |
| Mail | Lecture des comptes configurés dans Mail, des boîtes visibles et des messages exposés ; fichiers EML, pièces jointes exportables et métadonnées. La source EML est une représentation UTF-8 du texte brut fourni par Mail, sans garantie des octets originaux du serveur. Les indisponibilités sont signalées. |
| Signets Safari | Lecture du seul fichier Bookmarks.plist autorisé par l’utilisateur ; original, arbre JSON, signets HTML et liens de la liste de lecture. Aucun accès à l’historique, aux cookies, mots de passe ou autres bases Safari. |
| Destinations | Dossier du Mac, disque externe, NAS ou autre volume monté ; S3 natif avec endpoint personnalisé et choix d’adressage. Tests locaux de fichiers ; 17 contrôles du client S3/SigV4 sur serveur de test. Aucun accès réel à un NAS ou fournisseur S3 n’est revendiqué par ces tests. |
| Complète, incrémentale et archive | Complète et incrémentale ; conservation de toutes les versions activée par défaut. Le mode miroir conserve aussi les éléments retirés dans une corbeille datée. |
| Dépôt lisible sans l’app | JSONL, SHA256SUMS et guide bilingue. Sur cloud direct, métadonnées sous `Manifests/<id>/` et chemins depuis la racine Sauvilo. Tests avec `shasum`, noms Unicode, retours à la ligne et barres inverses. |
| Protection contre les suppressions | Éléments retirés et versions expirées conservés sous `Trash/`, accessibles à la restauration. La rétention déplace en corbeille et ne purge pas son contenu. Confirmation exigée si une source d’au moins 10 éléments perd au moins 10 éléments et au moins 20 % de son inventaire. |
| Écritures et reprise | Publication atomique locale, journal persistant de transaction, contrôles avant réutilisation d’un élément, reprise des téléchargements S3 par plages d’octets avec contrôle d’ETag ; les objets d’un téléversement interrompu sont réessayés, sans reprise garantie de ses parties déjà envoyées. Tests d’interruption et de réparation ; la disponibilité du volume et du fournisseur reste nécessaire. |
| Vérification | Rapide : présence et taille ; complète : SHA-256 ; test de restauration sur échantillon dans un dossier temporaire. Résultat accessible depuis les détails d’historique. |
| Restauration vers un dossier | Version, sélection, album ou période de création ; vérification avant publication, conservation des dates disponibles, absence d’écrasement et rapport final. Les filtres de période/album sélectionnent des fichiers individuels pour éviter qu’un dossier ne réintroduise des descendants exclus. |
| Tableau de bord et navigateur | Nombre d’éléments présents/sauvegardés, écarts après analyse, volume de la dernière copie, historique, tri, MIME, dates, poids, aperçu. Aperçu des ajouts/modifications/absences avant lancement manuel. Les tailles Photos inconnues sont exclues du total prévisionnel et sont connues lors du téléchargement. |
| Alertes et planification | Horaire, récurrence horaire/quotidienne/hebdomadaire, réglage par destination, attente du secteur, lancement au branchement d’un disque, débit limité ; alertes d’échec, destination débranchée et sauvegarde ancienne. Sauvilo doit rester ouvert. |

**Validation exécutée** : compilation Swift complète avec avertissements traités comme erreurs ; intégration locale couvrant sauvegarde complète, incrémentale et miroir, restauration actuelle/historique/corbeille, dates et MIME, import ancien format, intégrité, chiffrement et corruption, reprise ciblée, politiques de planification ; tests dédiés JSONL local/cloud et corbeille, identité Photos, staging de ressources Photos, calendrier et client S3 sur données synthétiques. Les nouveaux connecteurs Rappels, Notes, Mail et Safari sont couverts par des données synthétiques, la sérialisation et/ou la compilation des scripts ; ces tests ne lisent aucun compte personnel et ne prouvent pas l’exhaustivité d’un compte réel. Ces tests n’authentifient aucun compte Google, NAS ou fournisseur S3 réel.

**Test réel antérieur sur ce Mac, version 1.0.7 : sauvegarde vérifiée (791 éléments Photos, 262 contacts, 105 événements), reprise après arrêt et restauration de sept fichiers contrôlée par empreintes et dates. Voir Rapport-Sauvilo-1.0.7.txt.** Les autorisations Contacts, Photos, Calendrier et Automatisation, ainsi que le contenu effectivement accessible dans iCloud, sont propres à la session macOS et à ses réglages. Le résultat du test réel ne se déduit pas des tests synthétiques.

Restent hors du socle : clé de récupération indépendante, pilotage de Sauvilo par CLI/Raccourcis et préréglages de fournisseurs ; restauration directement dans Photos, photothèque partagée et réapplication garantie des retouches modifiables. iCloud Drive, Google Drive/Gmail et chiffrement sont déjà proposés ; leurs accès et leur périmètre sont décrits ci-dessous.

L’UUID Sauvilo est une identité de catalogue. Les identifiants PhotoKit restent des alias, le nom de fichier sert à l’affichage et l’empreinte SHA-256 au contrôle d’intégrité. La correspondance iCloud dépend des données de mapping disponibles et du contexte de compte. En cas d’ambiguïté, l’application signale un échec de correspondance. Une interface de résolution reste à développer.

### Services photo et Drive

Google Photos a retiré la lecture globale des photothèques existantes de sa Library API. Le Picker propose une sélection interactive. Takeout peut exporter des données et propose des exports planifiés. L’intégration actuelle de Sauvilo conserve les fichiers exportés par l’utilisateur.

Amazon Photos documente le téléchargement de médias sélectionnés. Aucune API publique actuelle pour sauvegarder automatiquement toute une photothèque n’a été identifiée lors de la vérification. Les exports téléchargés restent utilisables comme sources.

La sauvegarde depuis Google Drive et la sauvegarde générale vers Drive relèvent de conditions distinctes. Les conditions Drive prévoient un accord écrit préalable de Google pour sauvegarder le contenu d’une app vers Drive. La destination native du prototype doit donc être revue avant une diffusion publique de cet usage.

- [Identifiants PhotoKit](https://developer.apple.com/documentation/photos/phcloudidentifier)
- [Données d’ajustement Photos](https://developer.apple.com/documentation/photos/phadjustmentdata)
- [RFC 5545 et format ICS](https://datatracker.ietf.org/doc/html/rfc5545)
- [Évolution des API Google Photos](https://developers.google.com/photos/support/updates)
- [Exports Google Takeout](https://support.google.com/photos/answer/3024190?hl=en)
- [Téléchargement Amazon Photos](https://digprjsurvey.amazon.co.uk/csad/help/node/GVCELKY5JW77VE7W)
- [Conditions de l’API Drive](https://developers.google.com/workspace/drive/api/terms)

## Prise en main

1. Décompressez l’archive de l’application et déplacez **Sauvilo.app** dans **Applications**.
2. Ouvrez **Comptes et accès → iCloud → Configurer iCloud**. Choisissez **Sélectionner toutes les catégories prises en charge** ou sélectionnez les sept catégories natives une par une : Photos, iCloud Drive, Contacts, Calendriers, Rappels, Notes et Mail. La fiche **Couverture iCloud** décrit séparément chaque catégorie Apple, ses exports et ses limites. Les accès sont accordés via macOS au moment de la première sauvegarde.
3. Dans **Destinations**, choisissez un dossier dédié sur un disque, sur un volume monté ou chez un fournisseur cloud.
4. Cliquez sur **Sauvegarder maintenant**, examinez les ajouts, modifications et absences, puis confirmez. Une disparition massive exige une confirmation supplémentaire. Vérifiez ensuite le résultat dans **Historique → Détails → Vérifier** : rapide, complète ou test de restauration sur échantillon.
5. Dans **Navigateur**, sélectionnez une sauvegarde par date et destination. Vous pouvez rechercher et filtrer les éléments, les trier, et consulter leur taille, leur date de création, leur date de modification et leur type MIME. Les anciennes sauvegardes peuvent ne pas contenir certaines dates. Utilisez **Aperçu** pour ouvrir un fichier.
6. Pour récupérer des données, ouvrez **Restaurer**, sélectionnez un point de restauration, un album et/ou une période de création si nécessaire, puis sélectionnez les fichiers et choisissez leur dossier de récupération. Le rapport final indique le résultat et les éventuels problèmes. Les copies marquées **Corbeille** restent restaurables.

L’application fournie est signée localement et non notariée. Suivant les réglages de Gatekeeper, macOS peut vous demander de l’autoriser depuis **Réglages Système → Confidentialité et sécurité** après le premier essai d’ouverture. Utilisez uniquement la copie que vous avez téléchargée ici ou que vous avez compilée vous-même.

## Sources et destinations

| Service | Sauvegarder depuis | Sauvegarder vers |
| --- | --- | --- |
| Apple | Photos et vidéos de la photothèque accessible, Photos iCloud, albums partagés accessibles, iCloud Drive, dossiers du Mac, Contacts, Calendrier, Rappels et Notes | Dossier choisi sur le Mac |
| Google Drive | Connexion directe ou dossier disponible dans le Finder | Connexion directe ou dossier disponible dans le Finder |
| Gmail | Connexion Google avec autorisation de lecture. Les messages et pièces jointes sont conservés dans des fichiers .eml | — |
| Mail iCloud et autres comptes Mail | Connecteur natif en lecture seule des comptes configurés dans Mail, ou archives MBOX/EML ajoutées par l’assistant | — |
| Safari | Signets et liens de liste de lecture du fichier Bookmarks.plist explicitement autorisé ; autres données par export guidé | — |
| Amazon S3 | Bucket et préfixe S3 | Bucket et préfixe S3 |
| Google Photos, Amazon Photos | Archive ou fichiers exportés par l’utilisateur, ajoutés comme source **Exports et archives** | — |
| Disques externes, NAS, SFTP/WebDAV monté | Dossiers accessibles dans le Finder | Dossiers accessibles dans le Finder |
| Dropbox, OneDrive et services similaires | Dossiers disponibles dans le Finder | Dossiers disponibles dans le Finder |

### Compte Apple et iCloud

Sauvilo utilise le compte Apple connecté dans **Réglages Système → compte Apple → iCloud**. Activez la synchronisation de Photos et d’iCloud Drive et les catégories iCloud que vous souhaitez sauvegarder. Le bouton **Sélectionner toutes les catégories prises en charge** regroupe **Photos iCloud**, **iCloud Drive**, **Contacts iCloud**, **Calendriers iCloud**, **Rappels iCloud**, **Notes iCloud** et **Mail iCloud**. Il active les connecteurs proposés et ne prouve pas que les sept sources sont autorisées, synchronisées ou entièrement accessibles. Pour Contacts, Calendriers, Rappels et Notes, la détection automatique iCloud utilise notamment les noms exposés par macOS. Si le compte a un nom personnalisé ou si la détection échoue, ouvrez **Configurer → Choisir le compte** dans la source concernée et cochez le compte voulu. Ce choix explicite est prioritaire sur le filtre automatique et se conserve pour les sauvegardes suivantes. Pour limiter un premier test, sélectionnez **Choisir les données** et choisissez un petit dossier d’iCloud Drive.

L’export des calendriers demande l’accès complet à **Calendrier** et l’autorisation **Automatisation → Calendrier**. Sauvilo énumère en lecture seule les événements enregistrés dans l’app Calendrier, puis rapproche leurs informations EventKit. Autorisez ces accès dans **Réglages Système → Confidentialité et sécurité**. Aucun événement ni invitation n’est créé ou modifié. Les séries et exceptions accessibles sont conservées dans l’ICS ; si le rapprochement échoue, la source est signalée en erreur. Le rapport `Calendar Export - README.txt` indique les limitations : pièces jointes et propriétés privées du fournisseur non exposées, alarmes non prises en charge et exceptions éventuellement indisponibles. Les transitions VTIMEZONE couvrent 1900–2100 et les données TZif originales sont copiées ; au-delà, le lecteur doit utiliser une base de fuseaux à jour.

**Rappels** demande l’autorisation macOS d’accès à Rappels. Les listes et rappels accessibles, y compris terminés, sont exportés dans `Reminders.json`, `Lists/*.json` et des fichiers ICS VTODO. Le JSON conserve les valeurs publiques ; l’ICS est un format d’échange. EventKit n’expose pas fidèlement les sous-tâches, sections, tags, listes intelligentes, pièces jointes/images, attributions, collaboration, ordre des listes/éléments ni éléments récemment supprimés. Le guide `README-Reminders.txt` précise ce périmètre. Une récupération vers un dossier conserve ces fichiers ; leur réimportation dans Rappels et la reconstruction de ces fonctions ne sont pas promises.

**Notes** demande **Automatisation → Notes**. Sauvilo utilise seulement le dictionnaire de scripting livré par Apple ; il ne lit ni base privée ni cache SQLite. Les comptes, dossiers et appartenances sont indexés dans `Notes-Manifest.json`. Chaque note dispose de `index.html`, `note.txt`, `metadata.json` et des pièces jointes effectivement exposées par la commande native d’export. Le HTML original reste une donnée JSON ; l’aperçu applique une liste blanche et une politique CSP qui bloquent scripts et chargements réseau. Les liens CID résolus désignent les fichiers locaux. Les notes verrouillées ou indisponibles et les pièces jointes non exportables rendent le résultat partiel et sont identifiées dans le bilan. Les UUID Sauvilo des notes sont indépendants des titres, mais dépendent des identifiants publics de Notes ; un changement de ces identifiants, notamment entre Macs, peut changer l’identité. La récupération livre les fichiers et leur structure. Pour réimporter manuellement dans Notes, choisissez uniquement les fichiers `index.html` voulus ; le texte est une alternative, pas un second exemplaire à importer. Les droits de partage, règles de dossiers intelligents, historique collaboratif, mots de passe et autres attributs non exposés ne sont pas reconstruits. Validez une importation de test.

**Mail** demande **Automatisation → Mail**, avec le compte préalablement configuré dans l’app Mail. Le connecteur ne se connecte pas directement en IMAP et ne demande pas ses identifiants. Il lit uniquement les boîtes et messages que Mail expose, puis exporte la représentation UTF-8 du contenu brut en EML, des métadonnées JSON et les pièces jointes accessibles. Les octets exacts du message sur le serveur, les boîtes non exposées, les réglages, règles et fonctions privées ne sont pas garantis. Les messages ou pièces jointes indisponibles sont signalés. La sauvegarde ne modifie, ne déplace et n’envoie aucun message. Pour une autre méthode, choisissez **Assistant d’export → Mail**, exportez dans Mail avec **Boîte aux lettres → Exporter la boîte aux lettres**, puis ajoutez le dossier MBOX. La récupération des EML/MBOX se fait vers un dossier ; la réimportation dans Mail reste une action explicite de l’utilisateur.

**Safari : signets** demande de choisir le fichier `Bookmarks.plist` concerné, dans l’assistant d’autorisation de fichier. Sauvilo en conserve les octets et produit `Bookmarks.json` et `Bookmarks.html`, y compris les liens de liste de lecture exposés. Il ne télécharge pas les pages de lecture hors ligne et ne lit pas les autres bases Safari. Cela ne démontre pas la synchronisation complète de tous les appareils. Importez les signets HTML via le menu Fichier de Safari ; ne remplacez pas sa base active avec le fichier original archivé.

iCloud Drive ne contient pas à lui seul les données de toutes les apps iCloud. Les connecteurs ci-dessus ne constituent pas une image complète restaurable du compte Apple.

- [Configurer iCloud sur Mac](https://support.apple.com/fr-fr/102314)
- [Exporter une boîte aux lettres dans Mail](https://support.apple.com/fr-be/guide/mail/mlhlp1030/mac)

### Google Drive et Gmail

Activez **Google Drive API** pour Drive ou **Gmail API** pour Gmail dans votre projet Google Cloud, puis créez un client OAuth de type **Application de bureau**. Ajoutez votre compte comme utilisateur de test si l’écran de consentement du projet est en mode test. Dans Sauvilo, indiquez l’identifiant et le secret de ce client OAuth, puis cliquez sur **Connecter Google**. Le navigateur gère la connexion à Google. Sauvilo conserve les jetons dans le Trousseau macOS. **Comptes et accès → Gmail** ouvre la configuration propre aux e-mails. Gmail requiert l’autorisation de lecture séparée de celle de Drive. Restaurer un fichier .eml le récupère sur le Mac.

Utilisez des dossiers séparés pour la source et la destination. Choisissez un dossier de destination qui ne se trouve pas sous la source. Un client public utilisant les accès étendus à Drive peut nécessiter une validation par Google. Les documents Google Workspace sont exportés dans un format pris en charge lorsque Google l’autorise. Les refus du fournisseur remontent dans le bilan.

- [OAuth pour applications de bureau](https://developers.google.com/identity/protocols/oauth2/native-app)
- [Autorisations de Google Drive](https://developers.google.com/workspace/drive/api/guides/api-specific-auth)
- [Autorisations de Gmail](https://developers.google.com/workspace/gmail/api/auth/scopes)
- [Restrictions de Google Photos](https://developers.google.com/photos/support/updates)

### Amazon S3

Indiquez le bucket, sa région de signature et, si besoin, un préfixe. Pour un service compatible S3, ajoutez son endpoint HTTPS et choisissez l’adressage par chemin ou par sous-domaine selon sa documentation. Un endpoint personnalisé utilise l’adressage par chemin par défaut. Le jeton de session est facultatif. L’accès de lecture nécessite les permissions IAM `s3:ListBucket` et `s3:GetObject`. Une destination requiert aussi `s3:PutObject`, et `s3:AbortMultipartUpload` en cas d’interruption d’un téléversement multipartie. Le déplacement d’une version ou d’un élément retiré vers la corbeille requiert la copie/lecture et l’écriture des objets concernés. La rétention de Sauvilo ne purge pas ces objets ; toute règle de suppression ou de cycle de vie configurée chez le fournisseur reste indépendante. Les identifiants AWS et le jeton de session éventuel sont conservés dans le Trousseau macOS. Préférez un rôle ou une clé IAM limitée au bucket et au préfixe voulus.

Le dossier cloud monté apparaît comme une destination de type dossier. Une écriture vérifiée à cet emplacement confirme la copie lisible depuis le Mac. Avec les connecteurs directs Drive et S3, la vérification relit les nouveaux objets téléversés auprès du fournisseur. Sauvilo conserve ses versions expirées et éléments retirés sous son propre dossier `Trash/`. Si S3 Versioning ou un cycle de vie fournisseur est activé, ses effets sur les objets restent indépendants de cette conservation.

## Sauvegarde, versionnage et reprise

- **Incrémentielle** réutilise les copies précédentes inchangées. **Complète** recopie toutes les sources actives. **Miroir** présente une copie à jour de la sélection actuelle avec un aperçu des suppressions avant lancement manuel. Le réglage **Conserver toutes les versions (archive)** est activé par défaut. Si vous choisissez une rétention limitée, les versions plus anciennes sont déplacées vers une corbeille datée et restent cataloguées. Sauvilo ne purge pas cette corbeille automatiquement.
- Depuis l’accueil, ouvrez **Planification** pour choisir la fréquence et l’heure. Une sauvegarde horaire commence à la minute choisie, une sauvegarde quotidienne à l’heure choisie, et une sauvegarde hebdomadaire le jour et à l’heure choisis. L’écran indique la prochaine exécution prévue. Vous pouvez attendre l’alimentation secteur, lancer une sauvegarde au branchement du disque et limiter le débit en Mo/s. Une destination peut appliquer sa propre fréquence, son mode et sa rétention. L’application doit rester ouverte, éventuellement dans la barre des menus. Activez **Ouvrir à la connexion** pour qu’elle redémarre avec votre session.
- Pendant une sauvegarde, la barre indique les étapes d’analyse, de copie, de vérification et de finalisation. La copie affiche le pourcentage et le nombre d’éléments traités pour la source en cours. Si la destination est un service cloud, une étape d’envoi s’affiche. La pause prend effet au prochain point de contrôle. Les échecs partiels sont signalés dans l’historique. **Relancer** repasse par l’aperçu, puis reprend une transaction compatible ; le journal vérifie les éléments déjà écrits avant réutilisation. Une modification du réglage ou une source changée peut imposer une nouvelle copie. Les erreurs partielles restent consignées. L’application réessaie une sauvegarde planifiée interrompue ; l’option de lancement au branchement permet de reprendre lorsqu’un disque revient.
- Sur une destination locale ou montée, une nouvelle copie apparaît dans `Sauvilo/Versions/AAAA-MM-JJ HH.MM.SS/`, avec un dossier par source pour les copies non chiffrées. Les fichiers techniques sont regroupés dans `.sauvilo`. Le raccourci **Dernière sauvegarde** est proposé sur les volumes compatibles. Dans Sauvilo, **Ouvrir dans le Finder** ouvre le dossier de destination ou la copie locale choisie. Les anciennes copies restent lisibles à leur emplacement d’origine. La restauration intégrée vérifie l’intégrité avant d’écrire le résultat et évite d’écraser un fichier existant.
- Les versions locales incrémentales utilisent un clone APFS lorsque le volume l’autorise, sinon une copie physique. Le clonage réduit le travail et l’espace initial partagé, mais ne constitue pas une deuxième copie indépendante sur un autre disque. Sur un volume sans clonage, chaque version peut occuper l’espace complet. Le journal de reprise se trouve dans les fichiers techniques de la destination pour les volumes locaux et dans Application Support pour les destinations cloud ; ne le supprimez pas pendant une exécution.
- Les fichiers portables sont placés dans chaque version locale. Pour un cloud direct, téléchargez l’arborescence Sauvilo et lancez, depuis sa racine, `shasum -a 256 -c Manifests/<id>/SHA256SUMS`. Pour une archive cloud chiffrée, cette liste vérifie uniquement le manifeste chiffré et le guide : les objets doivent être déchiffrés puis comparés au checksum en clair du manifeste. Aucun hash de ciphertext distant n’est présenté comme vérifié sans lecture des octets.
- Pour retrouver des sauvegardes après un changement de Mac, sélectionnez le même dossier parent, bucket ou dossier Drive dans **Destinations**, puis **Importer les sauvegardes** dans le menu de la destination. Pour une archive chiffrée, saisissez d’abord le mot de passe utilisé sur l’ancien Mac.
- Les archives chiffrées protègent le contenu et le catalogue distant ou sur le disque de destination. Conservez le mot de passe séparément. Sauvilo utilise le Trousseau macOS pour planifier les sauvegardes chiffrées. Son index local d’historique réside dans le dossier Application Support de la session.
- Les données Photos sauvegardées dépendent de ce que PhotoKit expose pour chaque élément. La copie d’une recette d’ajustement ne suffit pas à garantir sa réapplication dans Photos. L’export Calendrier conserve les maîtres de séries et exceptions exposés par Calendrier/EventKit, sans fenêtre de dates globale arbitraire. Son rapport précise les informations omises. Les liens symboliques d’une source ne sont pas parcourus.

## English quick start

1. Unzip **Sauvilo.app** into Applications and choose **Settings → Language → English**.
2. Open **Accounts & Access → iCloud** and choose the seven supported native categories or select them individually: Photos, Drive, Contacts, Calendars, Reminders, Notes and Mail. Choose accounts explicitly when automatic detection is ambiguous. Calendar export needs Full Calendar Access and permission to automate Calendar; Notes and Mail also require their own Automation permissions. Native connectors read authorized, exposed content; enabling them does not prove complete iCloud coverage.
3. Add a destination: local folder, mounted NAS or native S3. Custom S3 endpoints use HTTPS; select path-style or virtual-host addressing according to the provider. Google Drive and Gmail have separate OAuth setups. Configure native Mail in the Mail app, or use its guided MBOX/EML export. Safari bookmarks use an explicitly authorized Bookmarks.plist; other Safari data uses a guided export. Google Photos and Amazon Photos use downloaded exports.
4. Choose **Back Up Now**, review added/changed/missing items, then confirm. A large disappearance requires explicit approval. Photos sizes may be unknown before download and are excluded from the displayed known-size total.
5. Use **Browser** to choose a backup and inspect size, original creation date, modification date, MIME type, albums and previews. Use **Restore Files**, optionally filter by creation period or album, select files and choose a recovery folder. The final report lists restored files and issues. Dated **Trash** points are recoverable too.
6. Use history details to run Quick Verification (presence/size), Full Verification (SHA-256) or a Sample Restore Test. Set recurrence/time, AC-power condition, disk-connection trigger and transfer limit in **Schedule**; keep Sauvilo running, optionally at login.

All versions are archived by default. Limited retention moves expired versions into dated Trash and never automatically purges it. Removed source items also remain recoverable. Local transactions keep an atomic resume journal; compatible retries validate staged items before reuse. APFS clones reduce incremental copy cost but share physical storage on the same volume; non-cloning volumes may require full physical copies.

Portable local backups contain JSONL, SHA256SUMS and a bilingual recovery guide. Cloud metadata is under `Manifests/<id>/`; run `shasum -a 256 -c Manifests/<id>/SHA256SUMS` from the downloaded Sauvilo root. For encrypted cloud archives, that list covers only the encrypted manifest and guide. Decrypt payloads and compare their plaintext against checksums inside the encrypted manifest.

Calendar export preserves exposed series masters, rules and exceptions without an arbitrary global date window. Its report explains unavailable attachments, provider-private properties, unsupported alarms and potentially inaccessible exceptions. Editable Photos adjustments are archived when exposed; faithful reapplication inside Photos is outside this release.

**Validation:** complete Swift typecheck, local backup/restore regression, synthetic Photos identity/staging, ICS, portable-manifest and local S3/SigV4 fixture tests. These do not validate real Google, NAS or S3 accounts. **Earlier real Mac test, version 1.0.7: verified backup (791 Photos items, 262 contacts, 105 calendar events), restart recovery and seven restored files checked by hashes and dates. See Rapport-Sauvilo-1.0.7.txt.**

## Compilation

Installez Xcode, puis lancez depuis le dossier des sources :

```sh
Packaging/build-app.sh
```

Le résultat est dans `.build/Sauvilo.app`. Pour compiler seulement l’architecture courante, utilisez `SAUVILO_NATIVE_ONLY=1`. Liquid Glass requiert un compilateur Swift 6.2 ou ultérieur et un SDK qui expose l’API, sur un système compatible ; sinon l’interface utilise les matériaux macOS standard. Pour distribuer à d’autres utilisateurs, fournissez une identité Developer ID via `SAUVILO_SIGNING_IDENTITY` et faites notarier l’application.

La suite d’intégration emploie des fichiers temporaires et des données synthétiques. Les scripts Notes/Mail/Calendrier y sont compilés, sans exécuter de requête sur les comptes personnels :

```sh
bash Packaging/test-core.sh
python3 Packaging/S3Fixture/run.py
```


Les tests ciblés suivants utilisent des données synthétiques. Ils ne valident pas un compte iCloud réel. La vérification complète de compilation est :

```sh
swiftc -swift-version 5 -warnings-as-errors -typecheck Sources/Sillage/*.swift
```

- `Packaging/CalendarSmoke.swift` couvre les horaires flottants, les heures UTC, les journées entières au changement d’heure, les alarmes et le repli UTF-8 des lignes ICS.
- `Packaging/IdentitySmoke.swift` couvre la persistance des UUID, les alias par contexte, la récupération de métadonnées et les écritures simultanées.

- Les tests de livraison `Packaging/Validation/` couvrent aussi les Rappels synthétiques, Notes et ses scripts (compilation seule), les sources Apple étendues et exports guidés, le chiffrement obligatoire des sources protégées, les séries ICS/VTIMEZONE, le staging Photos et les manifestes portables locaux, distants, chiffrés et déplacés en corbeille. Ils sont fournis avec les sources. `Packaging/test-core.sh` lance les contrôles sans lire les comptes personnels.
- `Packaging/S3Fixture/` est un serveur S3 local de test. Les contrôles ne nécessitent pas d’identifiants de fournisseur réel et n’attestent pas la compatibilité de tous les services S3.


## Couverture des catégories iCloud

Les interrupteurs de Réglages Système commandent la synchronisation Apple. Ils ne donnent pas à Sauvilo un accès global aux conteneurs privés de toutes les apps. **Comptes et accès → Couverture iCloud** présente 23 catégories avec leurs accès natifs, assistants et limites.

| Catégorie | Accès dans Sauvilo 1.0.8 |
| --- | --- |
| Photos, Drive, Contacts, Calendriers | Connecteurs natifs existants, sur données autorisées et accessibles. |
| Rappels, Notes, Mail | Connecteurs natifs en lecture seule ajoutés dans cette version, dans le périmètre des API publiques décrit ci-dessus. Guides d’export proposés en complément. |
| Safari | Signets et liens de lecture via un fichier local explicitement autorisé. Pour historique, mots de passe ou autres données, assistant d’export Safari puis sélection des fichiers ou du ZIP. La source d’export Safari exige le chiffrement. |
| Mots de passe et Trousseau | Assistant d’export CSV de mots de passe après authentification dans l’app Apple. Le Trousseau complet n’est pas exporté. La source créée exige une destination chiffrée. Credential Exchange de macOS 26 n’est pas implémenté dans cette version. |
| Pages, Numbers, Keynote | Dossiers ou documents autorisés, y compris ceux d’iCloud Drive, vérifiés par l’assistant de fichiers. La collaboration et ses droits ne sont pas recréés. |
| Raccourcis | Assistant pour les fichiers `.shortcut`. Sauvilo n’exécute pas les raccourcis et ne garantit pas la signature des conteneurs opaques ; Raccourcis la vérifie à l’import. Un lien iCloud seul ne remplace pas le fichier. |
| Freeform | Assistant d’export PDF, archive de consultation, sans reconstruction du tableau modifiable. |
| Dictaphone et messages vidéo FaceTime | Assistant pour les fichiers audio/vidéo sauvegardés par l’utilisateur. L’historique d’appels FaceTime n’est pas archivé. |
| Messages | Guide d’export de consultation et de pièces jointes accessibles. Aucun connecteur complet iCloud ni réimportation des conversations ; une copie locale ou un PDF ne garantit pas l’ensemble des messages et pièces jointes. |
| Wallet | Assistant pour les titres `.pkpass` que leur émetteur autorise à partager. Aucune sauvegarde des cartes Apple Pay ou du Wallet complet. |
| Maison, Bourse, Plans, Siri, Localiser | Guide et statut de couverture explicite ; aucune archive complète native de ces services dans cette version. |

### Actualiser un export guidé

L’assistant s’ouvre dans **Couverture iCloud → Assistant d’export**. Il explique les étapes et le format attendu, puis demande les fichiers déjà exportés. Il inventorie les fichiers, vérifie un format cohérent avec la catégorie et affiche un aperçu des chemins, la taille, la date de modification disponible et les limites. Ce contrôle ne prouve ni l’exhaustivité de l’export ni la validité cryptographique de toutes les signatures. Aucun raccourci ni archive n’est exécuté.

Confirmez la date réelle d’export, puis ajoutez ou actualisez la source. **Actualiser l’export…**, dans le menu de la source, reprend le guide et remplace la sélection en conservant son UUID. Sauvilo ne relance pas automatiquement l’export dans l’app d’origine : modifier un dossier ou sauvegarder ses fichiers n’actualise pas les données d’iCloud. La date déclarée est une information de provenance ; ce n’est pas une attestation de synchronisation. Une exportation ancienne est signalée dans l’interface et les notes de périmètre de l’exécution.

Le catalogue et les éléments archivés conservent la catégorie et la date d’export ; le navigateur et la restauration peuvent ainsi montrer l’origine de la copie. Les fichiers sources choisis sont sauvegardés comme des fichiers ordinaires, avec pièces jointes et fichiers annexes présents dans le dossier sélectionné. Vérifiez cet inventaire avant confirmation. Les sources Mots de passe et exports Safari sont bloquées sur toute destination non chiffrée, avant création d’une transaction ou écriture de données.

### Native connectors and guided exports — English

Version 1.0.8 adds native Reminders (public EventKit fields, including completed tasks; JSON and VTODO ICS), Notes (public read-only scripting, HTML/plaintext, available attachments and metadata) and Mail (visible configured mailboxes, exposed message source and available attachments). Permissions and source synchronization remain necessary. Notes previews use a restrictive offline CSP; original HTML stays JSON data. Locked notes, unavailable messages and missing attachments are reported rather than treated as successful empty content. Mail's UTF-8 representation is not guaranteed to preserve original server octets. None of these exports reconstructs every private feature or sharing right of the source app.

Safari bookmarks use only a user-authorized Bookmarks.plist; no passwords, history, cookies, offline Reading List pages or complete multi-device synchronization are implied. Other categories use the export guides in iCloud Coverage. Guides inspect the chosen files and ask for their actual export date. Refresh Export preserves the source UUID, but the user must recreate the export in the original app. The stored category/date records provenance, not completeness. Password and Safari export sources require encrypted destinations. Shortcuts are never executed; PDF renderings and selected Wallet passes do not represent fully editable Freeform boards or Apple Pay credentials.

Sources officielles : [copier les données iCloud](https://support.apple.com/fr-fr/108306), [import/export Notes](https://support.apple.com/guide/notes/import-export-and-print-notes-not201900c07/mac), [pièces jointes Notes](https://support.apple.com/en-nz/guide/notes/apd9953dabf9/mac), [EventKit Rappels](https://developer.apple.com/documentation/eventkit/ekreminder), [import/export Mail](https://support.apple.com/guide/mail/import-or-export-mailboxes-mlhlp1030/mac), [format d’export Safari](https://developer.apple.com/documentation/safariservices/importing-data-exported-from-safari), [export des mots de passe](https://support.apple.com/guide/passwords/mchl35b12625/mac), [Credential Exchange](https://developer.apple.com/documentation/authenticationservices/ascredentialimportmanager), [conteneurs CloudKit](https://developer.apple.com/icloud/cloudkit/designing/). Les dictionnaires publics de scripting inspectés sont livrés dans les applications Apple, notamment `/System/Applications/Notes.app/Contents/Resources/Notes.sdef` et celui de Mail. Les tests compilent leurs scripts sans lire les comptes personnels.
