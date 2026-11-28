# research — trouver ce qui est rentable

Scripts de recherche sur BTC, ETH, SOL et JUP, avec les frais de Jupiter. Ils s'appuient sur le
harnais Python de **candl** (`tradingview/research` de github.com/neuralabs-team/candl) : son cache
des archives Binance et ses ports d'indicateurs, chacun vérifié par candl contre TradingView.
Rien n'est copié depuis candl ; un clone voisin suffit (`../candl`), ou `CANDL_RESEARCH=…`.

```bash
python3 research/portfolio.py          # le portefeuille tendance, et ses variantes
python3 research/robustness.py         # le même avec d'autres réglages (plateau ou pic ?)
python3 research/regime_filters.py     # filtres de tendance un par un, contre l'achat-conservation
python3 research/trend_crossings.py    # croisements du Trend en 1D, trades complets
python3 research/dips_in_trend.py 4h   # replis 4h filtrés par la tendance journalière
python3 research/screen_candidates.py  # les candidats 4h du tri, trades complets
research/screen.sh                     # tri « layer 0 » de candl, tous les indicateurs (long)
```

La première exécution télécharge les archives (quelques minutes). Tout est en clôture de bougie.

## Méthode

- **Période gardée pour la fin** : 2020 → 2025 pour chercher, coupé en deux moitiés qui doivent
  être positives toutes les deux ; **2026 n'est regardé qu'à la fin**, une seule fois par idée.
- **Frais Jupiter** : 0,14 % aller-retour sur les perps (0,06 % + 0,06 % + marge d'impact), plus
  l'emprunt horaire (perps-api : 0,0015 %/h en long, 0,0007 %/h en short) ; 0,07 % par achat ou
  vente au comptant pour le portefeuille.
- **Tri d'abord** (`layer0.py` de candl) : rendement après un signal moins celui de n'importe
  quelle bougie. Un signal sans avantage à ce stade n'en aura pas avec une meilleure sortie.
- **Puis trades complets** : stop en ATR, objectif en R, sortie au temps ; une bougie qui touche
  le stop et l'objectif compte comme un stop.

## Résultats (28/11/2026)

**Les signaux à court terme ne battent pas les frais.** Nos signaux sniper (535 en 15m sur 30 jours,
`planlab`), les croisements du Trend en 4h, les z-scores, Williams VIX Fix, stochastiques,
weis-wave, filtrés ou non par la tendance journalière : entre −0,15 R et +0,05 R par trade, sans
régularité d'une moitié à l'autre. candl arrivait à la même conclusion pour son signal exhaustion :
« every search of exhaustion's exits ended where its layer 0 said it would — at what random
entries would have scored ». Et sa carte de liquidations n'est pas une meilleure cible qu'un
niveau quelconque à la même distance (`docs/METHOD.md` de candl).

**Ce qui tient : n'être investi qu'en tendance haussière journalière, taille selon la volatilité.**
BTC + ETH + SOL, un tiers chacun ; détenu quand le Trend v1.3 de candl (Heikin Ashi, EMA 30) est
vert et que la clôture est au-dessus de sa ligne, dans la part qui ramène la volatilité à 30 %/an ;
sinon en USDC.

| Portefeuille (volatilité visée 30 %) | 2020-09 → 2023 | 2023 → 2025 | 2026 (test) |
|---|---|---|---|
| Rendement | +32 %/an | +31 %/an | **+14 %** |
| Pire baisse | −26 % | −16 % | −13 % |
| Les trois détenus | +115 %/an, −85 % | +63 %/an, −49 % | −39 %, −50 % |

Par année (replay de l'app) : 2021 +76 %, 2022 −17 % (marché −80 %), 2023 +61 %, 2024 +32 %,
2025 +10 %, 2026 +14 % (marché −39 %). Investi en moyenne à 23 % du capital.

Robustesse (`robustness.py`) : EMA 20 à 80, Heikin Ashi ou non, décision hebdomadaire, entrée un
jour plus tard, frais triplés — toutes les variantes entre +22 et +38 %/an sur 2020-2025, et entre
−3 % et +14 % en 2026. Un plateau, pas un réglage chanceux. C'est l'effet le plus documenté des
marchés crypto (le momentum des séries temporelles), pas une découverte.

Ce qu'il ne fait pas : battre l'achat-conservation dans une année de bulle (2021 : +76 % contre
+1 150 %). Il échange une partie de la hausse contre des baisses trois à cinq fois plus petites,
ce qui est ce qui permet de composer.

Pistes secondaires, à confirmer : `accumulations` 4h en long, tenu 4 jours avec un stop à 2 ATR
(+0,15 R, +0,20 R, +0,17 R en 2026) ; les shorts du Trend 1D passent le tri mais perdent en absolu.

## Écarté

- Levier sur ce portefeuille : x2 sur perp ajoute surtout l'emprunt (~13 %/an sur un long tenu)
  et des baisses plus profondes.
- Long/short (short en tendance baissière) : meilleur en 2026, nettement pire en 2020-2025.
- JUP : en baisse depuis son lancement, aucune règle n'y gagne sur 2024-2025.
