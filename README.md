# Filetastic

Filutforsker for macOS med adresselinje som i en nettleser og én knapp for å vise skjulte filer.
Samme utseende og temaer som [FediMactastic](https://github.com/Gauteweb/FediMactastic): fem
fargetemaer (blått som standard) med skarpe hjørner og tynn kantlinje, og bakgrunnsbildet med slør
om du slår det på. Grensesnittet er på norsk (bokmål) når macOS bruker norsk, ellers på engelsk.

![Filetastic med favoritter og steder til venstre og fillisten til høyre](docs/Filetastic.jpg)

## Installere med Homebrew

```bash
brew install gauteweb/tap/filetastic
open "$(brew --prefix filetastic)/Filetastic.app"
```

Homebrew bygger appen fra kildekoden (krever Command Line Tools). Vil du ha den i Launchpad og
Spotlight, kan du lage en snarvei:

```bash
mkdir -p ~/Applications && ln -sf "$(brew --prefix filetastic)/Filetastic.app" ~/Applications/
```

## Bygge og starte

Krever macOS 14 eller nyere og bare **Command Line Tools** (ikke hele Xcode):

```bash
./build-app.sh             # bygger Filetastic.app
open Filetastic.app
./build-app.sh --install   # bygger og kopierer appen til ~/Applications
```

`CONFIG=debug ./build-app.sh` gir et debug-bygg.

## Funksjoner

- Adresselinje du kan skrive en sti i (⌘L), tilbake/fremover/opp og filter for mappen som vises.
- Liste- eller symbolvisning, sortering på navn, endringsdato, størrelse eller type, mapper først.
- Vis eller skjul skjulte filer med én knapp.
- Quick Look med mellomrom, og piltastene blar i fillisten mens forhåndsvisningen er åpen.
- Sidepanel med favoritter og tilkoblede disker. Høyreklikk på en mappe for å legge den til eller
  fjerne den fra favorittene. Papirkurven ligger nederst; slipp filer på den for å kaste dem, og
  høyreklikk eller trykk ⇧⌘⌫ for å tømme den (etter at du har bekreftet).
- Kopier, lim inn, dupliser, endre navn, ny mappe, dra og slipp (⌥ kopierer), og ⌘Z angrer.
- ⌘⌫ eller Delete (⌦) flytter til papirkurven. ⇧⌦ sletter permanent etter at du har bekreftet.
- Bunnlinjen viser antall objekter, ledig plass og samlet størrelse på det som er valgt
  (mapper telles med alt innhold).
- Åpne en mappe i Terminal, i [Tabby](https://tabby.sh) og i Claude Code (når de er installert).
  Claude Code starter i Tabby om Tabby finnes, ellers i Terminal.
- Tema-dialog med fem temaer, tekststørrelse for fillisten og valg for å vise bakgrunnsbildet
  (av som standard).

## Tilgang til beskyttede mapper

macOS spør første gang Filetastic åpner Skrivebord, Dokumenter eller Nedlastinger. For å se
papirkurven og andre beskyttede mapper må du gi Filetastic «Full disktilgang» under
**Systeminnstillinger → Personvern og sikkerhet**, og starte appen på nytt.

## Lisens

GPL-3.0-or-later. Se [LICENSE](LICENSE).
