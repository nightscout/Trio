#!/bin/zsh

# copied from Loop where this definition was used by more than one script
# initially we probably will not need that capability, but does no harm to keep it
# define parameters and arrays used by more than one script
#   These are always capitalized
#      TRIO_PROJECTS

# include this file in each script using
#   source scripts/define_commont_trio.sh

# define the TRIO_PROJECTS used by Trio where for Trio the .gitmodules points
#   to the downstream fork of loopandlearn (SyaiKit: nightscout)
#
# Kits track trio (upstream dev plus Trio carries); RoundWhiteDiscKit and
#   G6SensorKit track main
#
# There are scripts available in LoopWorkspace that update translations and make
#   sure the loopandlearn branches are up to date
TRIO_PROJECTS=( \
    loopandlearn:AccuChekKit:trio \
    trioneer-dev:G6SensorKit:main \
    loopandlearn:DanaKit:trio \
    loopandlearn:dexcom-share-client-swift:trio \
    loopandlearn:EversenseKit:trio \
    loopandlearn:G7SensorKit:trio \
    loopandlearn:LibreLoop:trio \
    loopandlearn:LibreTransmitter:trio \
    loopandlearn:LoopKit:trio \
    loopandlearn:MedtrumKit:trio \
    loopandlearn:MinimedKit:trio \
    loopandlearn:OmnipodKit:trio \
    loopandlearn:RileyLinkKit:trio \
    loopandlearn:RoundWhiteDiscKit:main \
    nightscout:SyaiKit:trio \
    loopandlearn:TidepoolService:trio \
)
