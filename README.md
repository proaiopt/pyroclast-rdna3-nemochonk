# pyroclast-rdna3-nemochonk

[Pyroclast](https://github.com/AlienTekOrigin/Pyroclast) met **NemoChonk Nano 95B** op één RX 7900 XTX, in een Proxmox-LXC.
Eén commando installeert alles, stelt de engine op de machine af en meet hem. Zelfde opzet als `strata-rdna3-qwen4-q6`.

> Status: de scripts zijn geschreven en getest zonder GPU (bouwen met een nagebootste GPU-compiler, meten tegen een nagebootste
> server). De eerste echte installatie is die van jou.

## 1. Op de Proxmox-host (eenmalig)

```sh
for f in host-check.sh set-memlock.sh; do curl -fsSLO https://raw.githubusercontent.com/proaiopt/pyroclast-rdna3-nemochonk/HEAD/host/$f; done
bash host-check.sh <CTID>      # alleen lezen: toont GPU, RAM, CPU en de regels voor de LXC-config
bash set-memlock.sh <CTID>     # zet memlock unlimited en nice; daarna: pct stop <CTID> && pct start <CTID>
```

De container heeft nodig: `/dev/kfd` en `/dev/dri/renderD*` doorgegeven (zie `host/proxmox-lxc.conf`), memlock unlimited,
**72 GiB RAM** (minimaal ~56), geen swap, **~90 GB vrije schijf**, bij voorkeur alle CPU-threads.
Er mag geen andere engine op de kaart draaien (ook niet in een andere container).

## 2. In de lege container

```sh
apt-get update -qq && apt-get install -y -qq curl ca-certificates && curl -fsSL https://raw.githubusercontent.com/proaiopt/pyroclast-rdna3-nemochonk/HEAD/install.sh | bash
```

Dit doet achter elkaar: toolchain, ROCm 10.2, Pyroclast (vaste commit) bouwen voor gfx1100, model downloaden en controleren,
service `pyroclast-nemochonk`, rooktest en beeldtest, afstellen (`pyr-tune`), meten (`pyr-bench`). Klaar = `AUTO KLAAR`.
Reken op 1 tot 2 uur, vooral afhankelijk van je downloadsnelheid (schatting). Opnieuw uitvoeren is veilig en gaat verder.

Daarna: `http://<ip-van-de-container>:8080` (chatpagina) en `/v1` (OpenAI-API).
**Pyroclast kent geen wachtwoord.** Iedereen op je netwerk kan erbij; alleen lokaal = `HOST=127.0.0.1`.

## Model kiezen (`/etc/pyroclast-nemochonk/pyr.conf`, daarna `pyr-apply` en `pyr-tune`)

| `MODEL=` | Bestand | Grootte | Opmerking |
| --- | --- | --- | --- |
| `origineel` (standaard) | ggml-org MXFP4 | 53 GB | het model zoals Mistral het uitbracht |
| `uncensored` | AtomicChat MXFP4_MOE | 53 GB | weigert veel minder; Pyroclast's eigen cijfers zijn hiermee gemeten |
| `gsq-iq3s` | ISTA-DASLab IQ3_S | 40 GB | minder RAM, meer experts in VRAM, iets trager lezen |
| `gsq-iq2xxs` | ISTA-DASLab IQ2_XXS | 28 GB | veel minder RAM, merkbaar minder goed in agent-taken |

Meteen met een ander model installeren kan door vóór stap 2 `pyr.conf.example` in je repo aan te passen.

## Commando's

| Commando | Doet |
| --- | --- |
| `pyr-status` | versie, instellingen, service, laatste meting |
| `pyr-bench` | dezelfde meting als bij Strata (4k/16k/64k) plus Pyroclast's protocol met 12 controlevragen |
| `pyr-tune` | snelste instellingen zoeken (`--reset` = standaard) |
| `pyr-apply` | wijzigingen in `pyr.conf` toepassen |
| `pyr-update` | nieuwste Pyroclast bouwen en testen; mislukt dat, dan terug (`--check`, `--back`) |
| `pyr-check` | controleert de container, verandert niets |

Log van de installatie: `/var/log/pyr-install.log`. Service: `journalctl -u pyroclast-nemochonk -f`.

## Wat er geoptimaliseerd is

- Alleen de kernels voor jouw kaart (gfx1100) en voor NemoChonk; de CPU-kant kiest zelf AVX2 of AVX-512.
- De rekenthreads volgen de fysieke cores die de **container** mag gebruiken, niet die van de host.
- `pyr-tune` meet VRAM-reserve (4, 3, 2 GiB), aantal threads en hugepages, en bewaart alleen wat minstens 2% wint en een
  lange prompt plus beeld overleeft.
- Draft-model (gokt vooruit) en beeldlezer staan aan; context tot 1.048.576 tokens.
- Op de host: `vm.compact_unevictable_allowed=0` (en `iommu=pt` als kernelparameter, als je dat nog niet hebt).

## Ter vergelijking

Pyroclast meldt zelf op een 7900 XTX met een Ryzen 9 9950X3D (Windows, `uncensored`): ~225 tok/s schrijven. Community-metingen
onder Linux op dezelfde kaart liggen rond 112 tot 172 tok/s. Wat jij haalt hangt vooral van je CPU en RAM-snelheid af.
