# MyTradingView

Alternative personnelle à TradingView : une app native SwiftUI pour **Mac** et **iPhone**, pensée pour l'**iPhone Duo** (écran extérieur plié / grand écran intérieur déplié).

## Ce qui est en place

**Graphique** (moteur maison, rendu `Canvas`, aligné au pixel)
- Bougies, Heikin Ashi, barres OHLC, ligne, zone — volume en surimpression
- Échelle de prix automatique, ou manuelle comme sur TradingView : en glissant sur l'axe des prix, puis en déplaçant le graphique verticalement (interrupteur AUTO toujours visible, bleu quand l'échelle est automatique). Axe du temps intelligent (heures → jours → mois → années selon le zoom), étirable en glissant sur les dates (sur Mac, vers la droite pour zoomer ; sur iPhone, vers la gauche)
- Légende en haut à gauche : le bouton ⌃ au bout de la ligne du symbole replie les lignes d'indicateurs (« ⌄ 2 » une fois repliées) pour libérer le graphique ; le choix est retenu
- Crosshair avec prix et date, légende OHLC de la bougie survolée, étiquette du dernier cours avec le **compte à rebours** avant la fermeture de la bougie, y compris en unité personnalisée et à la clôture de séance des actions (désactivable dans le menu du type de graphique)
- Historique chargé automatiquement quand on remonte dans le temps
- Temps réel : Binance en WebSocket ; Yahoo rafraîchi toutes les 10 à 60 s selon l'unité de temps

**Unités de temps personnalisées** — n'importe quelle durée : 12m, 18m, 48m, 83m, 116m, 125m, 184m, 2h, 6h, 8h, 3D, 15D, 54D, 2W, 3M… La barre d'outils reprend ta barre TradingView ; le bouton ⌄ (⌥⌘U) permet d'en créer, d'en retirer et de les réordonner.
- Chaque unité est construite à partir de la plus grande unité native de la source qui la divise (ex. 184m = 92 bougies de 2m sur Yahoo, 184 bougies de 1m sur Binance).
- Intraday : les bougies repartent de l'ouverture de chaque séance (00:00 UTC en crypto, 9:30 à New York), la dernière de la séance peut être plus courte — comme sur TradingView.
- Jours, semaines, mois : périodes comptées depuis 1970, donc stables quand l'historique se charge.

**Indicateur Trend** — moyenne simple 20 entourée de 4 bandes de chaque côté (moyenne ± k × écart lissé EMA 30), en zones colorées : ambre → orange → rouge orangé → rouge au-dessus, vert anis → vert → émeraude → cyan en dessous. Ruban EMA 9/14 bleu en tendance haussière, rouge en baissière. La légende indique la zone du prix (« Zone +2 · Orange »). Tous les réglages sont modifiables.

**Heatmap de liquidations** (cryptos Binance en USDT : BTC, SOL…) — où se trouvent les positions à effet de levier qui seraient liquidées si le prix y allait. À activer dans le menu du type de graphique, avec une période d'analyse de 3, 7 ou 30 jours.
- Bandes lumineuses : liquidations en attente, du violet (peu) au jaune (gros paquet). Une bande s'arrête là où le prix l'a atteinte et « consommée ».
- Profil sur le bord droit : ce qui est en attente maintenant (rouge = longs sous le prix, vert = shorts au-dessus). Les plus grosses grappes visibles sont étiquetées (« 58496 · 110M$ »), en étiquettes transparentes qui laissent voir le graphique.
- Points : liquidations réelles reçues en direct, de taille proportionnelle au montant.
- **Croisement avec Trend** : la ligne 🔥 de la légende donne la plus grosse grappe au-dessus et en dessous du prix, avec la zone Trend où elle tombe (« ↑ 74.26 15.3M$ ■ +2 · Orange »). Une grosse grappe posée sur une bande Trend est un niveau à surveiller (aimant, puis réaction possible).
- C'est une **estimation**, calculée à partir de l'open interest public des contrats perpétuels Binance. Personne ne publie les vraies positions des traders : les heatmaps de type Coinglass sont elles aussi des modèles. Le modèle : chaque hausse de l'open interest ouvre autant de longs que de shorts au prix moyen de la période, répartis sur des leviers de 5x à 100x. Une bougie qui atteint un niveau le liquide. Une baisse de l'open interest ferme les positions au prorata.

**Signaux sniper (BTC, SOL, JUP)** — bouton ⌖ de la barre d'outils. L'app surveille les trois cryptos sur une unité de temps choisie (15m par défaut) et note chaque bougie close de 1 à 5 : « LONG potentiel niveau 3 ».
- LONG : la mèche basse atteint une zone Trend profonde, des liquidations de longs y sont balayées, et la bougie rejette la zone. SHORT : l'inverse.
- Points : zone ±2 / ±3 / ±4 → 1 / 2 / 3 ; liquidations balayées par la bougie ou la précédente → 1, ou 2 si c'est une cascade ; mèche de rejet → 1 ; liquidations du camp opposé à portée → 1 ; prix qui longe déjà la bande → −1. Niveau = points − 1.
- La couleur commande : ±2 plafonne au niveau 3, ±3 au niveau 4, seul ±4 atteint 5. Sans mèche de rejet, le niveau reste à 2 au plus.
- Repères ▲ ▼ avec leur niveau sur le graphique, bannière quand une des deux dernières bougies a donné un signal, notification à partir du niveau choisi (3 par défaut).
- Journal des signaux, avec le plus grand mouvement en ta faveur et contre toi sur les 8 bougies suivantes. Bilan par niveau sur la période analysée (30 jours de 15m à 1h, 10 jours sous 15m), pour juger les réglages.
- Le Trend utilisé est celui du graphique (mêmes réglages). Les liquidations sont l'estimation décrite plus haut : ce sont des repères à vérifier, pas des ordres.

**Portefeuille tendance (BTC, ETH, SOL)** — écran Signaux › Portefeuille tendance. La stratégie qui a tenu au replay, 2026 comprise : chaque crypto a un tiers du capital et n'est détenue que quand la tendance journalière est haussière (Trend v1.3 de candl : bougie Heikin Ashi lissée par une EMA 30, verte, et clôture au-dessus de sa ligne), dans la part qui ramène sa volatilité à 30 %/an (20 % ou 50 % au choix). Le reste attend en USDC.
- Montants du jour pour le capital indiqué, état de chaque crypto (investi / à plat, écart à la ligne, volatilité, depuis quand), notification quand une crypto entre dans sa tendance ou en sort, après la clôture de 00:00 UTC.
- Replay depuis 2020 sur l'historique Binance, frais compris : courbe face aux trois cryptos détenues, bilan par année (2022 −17 % quand le marché faisait −80 %, 2026 +14 % pour −39 %).
- À suivre au comptant sur Jupiter (échanges USDC ↔ SOL, wBTC, ETH), sans levier. Le détail de la recherche est dans `research/`.

**Mon wallet (lecture seule)** — Signaux › Mes positions Jupiter. Colle l'adresse de ton wallet Solana : l'app lit tes positions perps Jupiter (taille, mise, levier, entrée, liquidation, PnL, TP/SL) toutes les 30 s, celles du pool JLP (SOL, ETH, BTC) comme celles des marchés bêta sur le carnet d'ordres GUM (JUP…) et prévient si l'une s'approche à moins de 3 % de sa liquidation ; elle lit aussi tes soldes USDC, SOL, BTC (wBTC, cbBTC), ETH et JUP, valorisés aux prix de Jupiter. Dans le portefeuille tendance, « Capital = mon wallet » compare ce que tu détiens aux montants du jour et dit quoi acheter ou vendre (écarts de moins de 5 % laissés). Aucune clé : l'app ne peut rien signer. Sources : RPC Solana public, `lite-api.jup.ag/price/v3`, `perps-api.jup.ag/v1/positions` (non documenté ; format relevé par jupiter-perps-service de candl), et pour les marchés bêta `api.gum.ag/app/v1/perps/accounts` (API publique de GUM, sans clé ; un ordre limite reduce-only y compte comme TP, les ordres stop sont seulement comptés). L'adresse passe d'un appareil à l'autre par le dossier de synchro, jamais par le dépôt.

**Plan Jupiter** — chaque signal vient avec un plan pour Jupiter Perps : TP, levier, prix de liquidation, gain au TP et perte si liquidé, sur la mise.
- Marchés : SOL et BTC sur le pool JLP (0,06 % à l'ouverture et à la fermeture, emprunt horaire, liquidation quand il reste 1/500 de la taille, levier jusqu'à x250, TP/SL possibles) ; JUP sur les marchés bêta à carnet d'ordres (0,035 %, funding, marge de maintien 2,5 % + 0,75 % de frais de liquidation, x20 au plus, pas de TP/SL : l'app prévient au TP).
- Le TP et le levier viennent de l'historique : chaque signal des 30 derniers jours (BTC, SOL et JUP, de niveau au moins égal à celui des notifications) est rejoué avec le plan, à la volatilité du moment (mouvements en unités Trend). Fin d'un trade rejoué : TP, liquidation (comptée d'abord si une bougie touche les deux), ou fermeture après 8 bougies.
- Levier au plus égal à celui qui aurait liquidé un signal sur 20. Le levier et le TP ne sont conseillés que si le meilleur plan a gagné nettement : moyenne moins deux erreurs-types encore positive, sur 50 signaux au moins, et positive sur la moitié ancienne comme sur la récente. Sinon : « pas d'avantage mesuré », et x10 par défaut (ou le levier choisi dans les réglages).
- Écran du plan (journal, bannière du graphique) : choix du TP et du levier avec, pour chacun, la part de TP atteints ou de liquidations et le résultat moyen par trade.
- Sur le graphique : zone verte de l'entrée au TP, rouge jusqu'à la liquidation, sur les 8 bougies du plan, et étiquettes sur l'axe des prix.
- Suivi : le journal note comment chaque plan finit (TP, liquidation, fin du plan) ; notification à la fin du plan d'un signal notifié, dès que le prix touche le TP ou la liquidation, même en cours de bougie.
- Constat au 28/11/2026, sur 535 signaux en 15m : aucun couple TP / levier n'aurait battu les frais. Les signaux ont besoin d'un meilleur réglage avant d'engager de l'argent.

**Autres indicateurs** — SMA, EMA, Bollinger, VWAP, RSI, MACD, Stochastique, ATR (conventions Pine Script : EMA/RMA amorcées par une SMA, écart-type de population…). Période, couleur et visibilité sont réglables et sauvegardées.

**Dessins** — lignes de tendance, niveaux horizontaux, retracements de Fibonacci
- Ancrés en temps et en prix : ils restent en place quand on zoome, qu'on charge de l'historique ou qu'on change d'unité de temps
- Création en glissant d'un point à l'autre, ou en touchant / cliquant deux points ; **aimant** optionnel qui accroche les points aux plus hauts, plus bas, ouvertures et clôtures
- Sélection, déplacement, poignées pour remodeler, 7 couleurs, prolongement vers la droite, suppression
- **Alerte depuis une ligne** : la cloche de la barre de sélection crée directement une alerte au prix d'un niveau horizontal (niveaux de position compris), d'un niveau de Fibonacci au choix, ou d'une ligne de position Jupiter
- Sur iPhone, un dessin doit d'abord être sélectionné (toucher) pour être déplacé : faire défiler le graphique ne le bouge jamais par accident
- **Niveaux de position** (menu des dessins › Niveau de position, ou le bouton de type d'un niveau sélectionné) : LONG / SHORT ouvert (vert), LONG / SHORT fermé (gris, tirets), liquidation (rouge), dernier take profit (or, tirets), take profit visé (or). Sur une position ouverte, « Taille » prend la mise et le levier (taille = mise × levier) ; la ligne affiche alors son PnL au cours actuel, et le TP visé le gain à son prix (« TP visé · +1.76 % → +16.36 $ (+41 %) »), recalculé pendant qu'on déplace les lignes. Frais d'ouverture et de fermeture Jupiter compris sur SOL, BTC, ETH et JUP (pas l'emprunt horaire) ; la liquidation affiche sa distance au cours. Le gain se rapporte à ta vraie position Jupiter s'il y en a une sur le symbole, sinon à la dernière position ouverte dessinée
- **Tes positions Jupiter, automatiquement** (wallet relié) : sur le graphique de leur symbole, l'entrée (levier, taille, PnL frais compris, suivi en direct au cours du graphique : celui de Jupiter déplacé du mouvement depuis sa lecture), la liquidation avec sa distance au cours, et les TP / SL posés sur Jupiter avec le gain ou la perte à leur prix (au prorata pour un ordre partiel). Lues toutes les 30 s, non modifiables, elles suivent la vraie position, y compris sur les marchés bêta du carnet d'ordres (JUP). Une étiquette « PnL +5.62 $ (+7.9 %) » verte ou rouge, transparente (contour et texte de sa couleur, le graphique visible dessous), suit le dernier prix, contre l'axe, et reste visible quel que soit le zoom (sans position réelle : celle d'un niveau « ouvert » dessiné avec sa taille). Et la **dernière position fermée** du symbole (pool JLP seulement : GUM ne publie pas l'historique des trades perps), tirée de l'historique des trades Jupiter (`perps-api.jup.ag/v1/trades`, 100 derniers trades) : son entrée en gris avec le levier, la taille et le profit réalisé net de tous les frais (« LONG fermé x5 · 6 435 $ · Profit réalisé +408 $ (+32 %) · 3 déc. ») et sa sortie : « Dernier TP » en or avec le gain net de tous les frais, « Liquidé » ou « SL touché » en rouge, « Sortie » en gris pour une perte prise à la main. L'historique vaut pour les positions fermées app fermée, sur tous les appareils. Option « Afficher sur le graphique » dans Mon wallet, qui liste aussi les 10 dernières positions fermées. Ces lignes se sélectionnent d'un toucher (sans se déplacer : elles suivent Jupiter) et leur barre pose une **alerte à leur prix**
- Sauvegardés par symbole

**Alertes de prix**
- **Posées sur le graphique**, sans formulaire : toucher la cloche de la barre d'outils (⌥A sur Mac), puis le graphique au prix voulu. La ligne suit le doigt (le pointeur sur Mac) et se pose au lâcher. Cloche maintenue : la liste des alertes
- Une seule règle : l'alerte se déclenche dès que le prix **touche** son niveau, par le haut ou par le bas (plus de « croise », « au-dessus », « en dessous »). Les alertes d'avant s'y plient aussi
- Ligne pointillée ambre et étiquette 🔔 sur le graphique. **Une alerte déclenchée reste** : ligne grise et étiquette 🔕, jusqu'à ce qu'on la supprime. Sa barre dit quand elle s'est déclenchée et la **réactive** d'un toucher ; la déplacer la réactive aussi. Liste des alertes actives et historique des déclenchées
- Sur le graphique, une alerte se **sélectionne** comme un niveau (toucher / cliquer sa ligne) : poignée, et barre avec son niveau, « modifier » (prix, note) et « supprimer » (⌘⌫ sur Mac). **Glisser** l'alerte sélectionnée la déplace, le prix suit en direct ; au lâcher elle est réarmée au nouveau niveau. Une alerte posée sur un niveau dessiné : un second toucher passe de l'un à l'autre
- Notification locale, bannière même app ouverte ; la toucher ouvre le graphique concerné
- **Sur l'iPhone, app fermée, par ntfy** : iOS ne laisse pas une app surveiller les prix en arrière-plan, et le vrai push demande le compte développeur payant. Le Mac, qui surveille tant qu'il est éveillé, relaie donc chaque notification (alertes de prix et de zone, signaux, liquidation) à [ntfy](https://ntfy.sh), gratuit et sans compte : l'app ntfy de l'iPhone, abonnée au même sujet secret, sonne aussitôt, et la toucher ouvre le graphique (`mytradingview://chart?instrument=…`). Réglages → Notifications sur l'iPhone : sujet à copier dans ntfy, interrupteur et sujet partagés par la synchro, notification test, « Empêcher la mise en veille du Mac » (l'app est aussi tenue hors App Nap). Le texte des alertes transite par ntfy.sh, lisible seulement avec le sujet
- Une alerte déclenchée sur l'autre appareil (le Mac, souvent) est notifiée aussi à la synchro qui l'apprend, si c'était dans le dernier quart d'heure ; sur l'iPhone, seulement sans ntfy (qui l'a déjà apportée)
- **Alertes de zone Trend** : « préviens-moi quand le prix touche la couleur X, sur l'unité de temps T, pour l'actif A » (ex. SOL en 83m, zone −3 émeraude). Mode « une seule fois » (à l'entrée dans la zone) ou « une fois par bougie ». Chaque couple actif / unité surveillé a son propre flux de données, indépendant du graphique affiché ; la bande visée apparaît avec une cloche de sa couleur sur l'axe des prix. Création depuis la cloche (« + » → Alerte de zone Trend) ou depuis le menu de la légende Trend.
- Mac : vérifiées tant que l'app tourne, même fenêtre fermée. iPhone : vérifiées app ouverte, et de temps en temps en arrière-plan quand iOS réveille l'app (il choisit quand ; jamais garanti, rarement en mode économie d'énergie)
- Rien ne tourne pendant que le Mac dort (capot fermé) ni pendant qu'iOS suspend l'app. Au retour, les bougies 1 minute de la période non surveillée sont relues : un niveau franchi entre-temps est notifié avec son heure (« Prix touché : 70,00 à 03:22 — cours actuel : 71,64 »), même si le prix est revenu depuis. Le dernier prix vu reste sur l'appareil (non synchronisé). Les zones Trend, elles, reprennent seulement leur surveillance

**Synchro Mac ↔ iPhone par iCloud Drive** (gratuite) — Réglages → Synchronisation → « Choisir le dossier iCloud Drive… », en choisissant le même dossier sur chaque appareil (par exemple iCloud Drive › MyTradingView). Sont partagés : la watchlist, les indicateurs, les unités de temps, les dessins, les alertes et l'adresse du wallet (ses positions Jupiter s'affichent ainsi sur les deux graphiques).
- Chaque appareil n'écrit que son propre fichier dans le dossier : iCloud Drive n'a jamais de conflit à résoudre.
- À l'ouverture de l'app, puis toutes les 15 s, chaque appareil lit les fichiers des autres et garde, donnée par donnée, la version modifiée le plus récemment.
- Quand un deuxième appareil rejoint un dossier qui contient déjà des données, l'app demande lesquelles garder.

La synchro par le stockage clé-valeur iCloud, plus immédiate, reste prête pour un compte développeur payant (voir « Activer iCloud » plus bas) : Apple réserve la capability iCloud au programme Apple Developer payant.

**Marchés**
- Crypto via **Binance** (sans clé, temps réel)
- Actions, indices, ETF, forex, futures via **Yahoo Finance** (sans clé)
- Watchlist en sections repliables (comme TradingView), cours et variation en direct, recherche unifiée des deux sources
- **Paires** (ratio de deux prix, comme « BTCUSDT/SOLUSDT » sur TradingView) : taper `BTC/SOL`, `TSLA:SPCX` ou même `BTCSOL` dans la recherche propose la paire, à ouvrir ou mettre en watchlist comme un symbole. Chaque côté est pris chez Binance (sa paire en USDT) ou Yahoo, les paires d'une seule source en premier. Le graphique est toujours une **ligne** (une bougie de paire ne connaît que son ouverture et sa clôture : les plus hauts des deux côtés ne tombent pas au même moment) ; cours, variation du jour, pré / post-market, alertes et indicateurs suivent le ratio. En direct si les deux côtés sont chez Binance, actualisé sinon. Une paire mêlant crypto et action garde les heures de l'action
- **Pré / post-market** des actions et ETF américains, comme le second pourcentage de TradingView : « 🌅 Pré +0.39 % » avant l'ouverture, « 🌙 Post −1.20 % » après la clôture (jusqu'au pré-market suivant), comparés à la dernière clôture. Dans la watchlist sous la variation du jour, et avec le prix dans la légende du graphique. Source : barres 5 min de Yahoo avec les heures étendues (`includePrePost`)
- **Tri** de chaque section (bouton ⇅) : ordre manuel, variation du jour ou pré / post-market, hausses ou baisses d'abord ; les symboles sans valeur (pas d'heures étendues) restent en fin, dans leur ordre. Le déplacement à la main revient avec l'ordre manuel
- Logos officiels dans la watchlist et la recherche. Pour les cryptos, c'est celui que Binance affiche pour l'actif. Pour les actions et les ETF, c'est celui publié par Financial Modeling Prep pour le ticker. Chaque logo est téléchargé une seule fois puis gardé sur l'appareil ; les indices et le forex gardent une icône générique.
- Couleurs des bougies : vert / rouge ou jaune / cyan (Réglages)

**Interface adaptative**
- Mac, iPad, iPhone Duo déplié : watchlist en barre latérale + graphique
- iPhone, iPhone Duo plié : graphique **plein écran**, barre d'outils **en bas** (à portée de pouce). La barre d'état et la barre de navigation sont masquées : sur l'écran extérieur du Duo, iOS 27 les range sinon dans une colonne verticale à droite, que le graphique récupère. Le bouton ☰ de la barre d'outils ramène à la watchlist ; toucher le symbole en haut de la légende permet d'en changer, un appui long l'ajoute à la watchlist (ou l'en retire)
- La watchlist y est aussi **plein écran** : lignes d'un bord à l'autre, sans barre de navigation ni colonne de l'horloge, et ses boutons dans une barre en bas (réglages, tri ⇅, ajout +, et « BTC/SOL › » pour revenir au graphique affiché)
- Plier / déplier bascule d'une disposition à l'autre sans perdre l'état ; 120 Hz ProMotion activé

**Gestes**

| | Mac | iPhone / iPad |
|---|---|---|
| Défiler | glisser, trackpad horizontal, ⇧ + molette | glisser (avec inertie) |
| Zoomer | molette, pincer, trackpad vertical | pincer |
| Étirer / tasser les prix | glisser verticalement sur l'axe des prix (vers le haut = étirer), ou molette au-dessus | glisser verticalement sur l'axe des prix |
| Étirer / tasser le temps | glisser horizontalement sur les dates (vers la droite = étirer) | glisser horizontalement sur les dates |
| Échelle des prix automatique | interrupteur AUTO (coin en bas à droite : bleu = auto, encadré = réglée à la main ; le toucher fige ou rétablit l'auto), ou double-clic sur l'axe des prix | interrupteur AUTO, ou double-tap sur l'axe des prix (deux petits glissements rapides sur un axe ne comptent pas comme un double-tap) |
| Crosshair | survol du pointeur | appui long, puis glisser |
| Revenir au présent | double-clic, bouton » | double-tap, bouton » |
| Dessiner | outil choisi, puis glisser ou deux clics | outil choisi, puis glisser ou deux touchers |

**Raccourcis** (Mac, et iPad / Duo avec clavier)

| | |
|---|---|
| ⌘K | rechercher un symbole |
| ⌘I | indicateurs |
| ⌘1 … ⌘9 | 9 premières unités de la barre |
| ⌥⌘U | unités de temps personnalisées |
| ⌥T / ⌥H / ⌥F | ligne de tendance / niveau horizontal / Fibonacci |
| ⌘⌫ | supprimer le dessin sélectionné |
| ⌥A / ⇧⌘A | placer une alerte / liste des alertes |
| ⌘R / ⌥⌘R | recharger / revenir aux dernières bougies |

## Démarrer

1. Ouvrir `MyTradingView.xcodeproj` dans Xcode.
2. **Mac** : destination « My Mac » → ▶︎ (signature locale, aucun compte requis).
3. **iPhone Duo** : *Signing & Capabilities → Team* = ton compte Apple ; brancher l'iPhone, activer le mode développeur (Réglages → Confidentialité et sécurité → Mode développeur), puis ▶︎. Avec une équipe personnelle, si l'app refuse un jour de s'ouvrir, relance-la depuis Xcode pour renouveler sa signature.
4. Accepter les notifications (demandé à la création de la première alerte).

En ligne de commande, sans ouvrir Xcode (iPhone branché et déverrouillé) :

```sh
xcodebuild -project MyTradingView.xcodeproj -scheme MyTradingView \
  -destination 'generic/platform=iOS' -derivedDataPath build -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> build/Build/Products/Debug-iphoneos/MyTradingView.app
```

### Activer iCloud (programme Apple Developer payant)

1. Dans Xcode, *Signing & Capabilities* : choisir l'équipe du programme payant, puis *+ Capability → iCloud* et cocher **Key-value storage** (à faire pour iOS et macOS).
2. Sur Mac, *Signing Certificate* : remplacer « Sign to Run Locally » par **Development**.
3. Lancer d'abord l'app sur l'appareil qui a tes données (le Mac, par exemple) : il les envoie dans iCloud, puis l'autre appareil les récupère.

## Architecture

```
MyTradingView/              App SwiftUI (une seule cible Mac + iOS)
  App/                      Point d'entrée, état racine (AppModel), navigation adaptative,
                            QuoteHub (cotations en direct partagées)
  Chart/                    Moteur de graphique : rendu Canvas, géométrie, gestes, légendes,
                            contrôles de dessin, thème
  Features/                 Écrans : Chart (+ dessins, indicateurs), Watchlist, Alerts, Search, Settings, Signals, Allocation, Wallet
  Support/                  Persistance (UserDefaults), synchro (dossier iCloud Drive, ou iCloud),
                            couleurs, formats de date
Packages/TradingCore/       Package Swift sans UI, testable en ligne de commande
  Models/                   Candle, Timeframe, Instrument, Quote
  Data/                     Fournisseurs Binance et Yahoo (REST + WebSocket), paires (ratio des deux), traitement des bougies,
                            TimeframePlan (unités personnalisées construites depuis les unités natives)
  Indicators/               Calculs d'analyse technique, moteur d'indicateurs, zones Trend
  Drawings/                 Dessins ancrés en temps / prix, niveaux de Fibonacci, niveaux de position (gain au TP)
  Alerts/                   Alertes de prix et de zone Trend (détection des franchissements)
  Sync/                     Fichiers de synchro par appareil et règle de fusion (la plus récente gagne)
  Signals/                  Moteur de signaux sniper (zones Trend × liquidations), niveaux 1 à 5 ; marchés Jupiter et plans de trade
  Allocation/               Portefeuille tendance : positions selon le Trend v1.3 et la volatilité, replay
  Wallet/                   Lecture d'un wallet Solana (soldes, prix, perps Jupiter), rééquilibrage
  Liquidity/                Heatmap de liquidations estimée (modèle sur l'open interest),
                            API publique des futures Binance (open interest, liquidations en direct)
  Chart/                    Viewport (zoom / défilement), correspondance temps ↔ barre,
                            graduations, repères temporels, formats de prix
Config/                     Info.plist (120 Hz), entitlements (sandbox macOS, iCloud)
research/                   Scripts Python de recherche (sur le harnais de candl) et leurs résultats
```

- **Ajouter une source de données** (Polygon, Alpaca, Twelve Data…) : implémenter le protocole `MarketDataProvider` dans `TradingCore/Data`, puis l'enregistrer dans `ProviderRegistry` et `DataSource`.
- **Ajouter un indicateur** : un cas dans `IndicatorKind`, son calcul dans `TA`, sa sortie dans `IndicatorEngine.compute`, et ses paramètres dans `IndicatorEditor`.
- **Ajouter un outil de dessin** : un cas dans `DrawingKind`, sa forme dans `DrawingShapes` (dessin + détection du toucher) et son rendu dans `ChartRenderer.draw(_:in:selected:)`.

## Tests

Le cœur (`TradingCore`) a 153 tests : indicateurs (dont Trend), unités personnalisées (83m sur 24 h, 116m ancré à 9:30, 15D stable), traitement des bougies, maths du graphique, dessins (dont les niveaux de position : couleurs, gain au TP frais Jupiter compris, position de référence, lecture des anciens dessins), alertes de prix (déclenchées au toucher du niveau, des deux côtés, dont un toucher retrouvé dans les bougies après coup) et de zone, heatmap de liquidations (niveaux par levier, balayage par le prix, échelle d'affichage), échelle manuelle des prix, fusion de la synchro, heure de fermeture des bougies (séances, week-ends, changement d'heure), moteur de signaux, plans Jupiter (liquidation selon les formules de Jupiter, trades rejoués, levier sûr, verdict), Trend v1.3 de candl (Heikin Ashi, lignes, bandes ; à l'identique du port Python de candl sur 2 494 jours) portefeuille tendance (volatilité, positions, replay) et wallet Solana (positions perps telles que perps-api et GUM les renvoient, ordres TP / SL dans les deux formats de prix, niveaux tirés d'une vraie position, PnL au cours, positions fermées reconstruites depuis les trades : entrée moyenne, sortie, gain net, levier, compte réutilisé, soldes, prix, ordres de rééquilibrage), paires (symbole, bougies en ratio, côtés aux heures différentes, cours et pré / post-market, lecture de « BTC/SOL », « TSLA:SPCX » et « BTCSOL », unités servies par les deux côtés), décodage des API (dont le pré / post-market de Yahoo), et des tests « live » qui interrogent les vraies API (dont 83m sur Binance, 184m / 3D sur Yahoo, l'open interest des futures SOL, et les paires BTC/SOL et TSLA/SPCX).

```sh
cd Packages/TradingCore
swift test                    # tests hors réseau
LIVE_TESTS=1 swift test       # + appels réels Binance / Yahoo
```

## À savoir

- **Yahoo Finance** est une API non officielle et gratuite, adaptée à un usage personnel. Les cours peuvent être différés selon la place de cotation. L'historique intraday est limité par Yahoo : environ 30 jours en 1m, 60 jours de 2m à 30m, 2 ans en 1h — ce qui limite aussi les unités construites dessus (ex. 83m sur une action : ~30 jours ; 184m : ~60 jours). En crypto (Binance), pas de limite.
- **Trend** : calcul déduit de l'apparence et des réglages de ton script TradingView ; avec le code Pine du script, il peut être aligné exactement.
- **Binance** : les cours viennent des paires spot, via les points d'accès publics de données de marché. La heatmap de liquidations utilise en plus les données publiques des contrats perpétuels USDT ; Binance ne garde que 30 jours d'historique d'open interest, d'où la période maximale de 30 jours.
- **Synchro** : si une même donnée (la watchlist, par exemple) est modifiée sur les deux appareils entre deux synchros, la modification la plus récente l'emporte. Sur iPhone, la synchro se fait l'app ouverte. iCloud Drive met de quelques secondes à environ une minute pour transmettre un changement.
- « TradingView » est une marque déposée : il faudra renommer l'app si elle est un jour distribuée.

## Prochaines étapes possibles

1. Alertes de liquidation : prix qui s'approche d'une grosse grappe, ou grappe qui se forme sur une bande Trend
2. Autres outils de dessin : rectangles, canaux parallèles, textes, mesure
3. Alertes sur d'autres indicateurs (RSI > 70, croisement du ruban Trend…) ; alertes même Mac endormi (il faudrait un serveur qui surveille les prix et pousse vers ntfy)
4. Plusieurs graphiques côte à côte (Mac, iPhone Duo déplié)
5. Échelle logarithmique ou en %, comparaison de symboles
6. Widgets et Live Activities
7. Source de données pro avec clé API stockée dans le trousseau
