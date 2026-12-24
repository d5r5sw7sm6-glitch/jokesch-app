#!/usr/bin/env python3
"""Setzt die echten Bilder und das Video in bearbeitbar.pptx ein.
Aufruf in bau/: python3 tausch.py   (braucht platte1.png, platte2.png, platte4.png, platte5.png, platte6.png, poster.png, Jokesch-App-Teaser.mp4)"""
import zipfile
neu = {"ppt/media/image1.png": "platte1.png", "ppt/media/image2.png": "platte2.png", "ppt/media/image3.png": "poster.png",
       "ppt/media/image4.png": "platte4.png", "ppt/media/image5.png": "platte5.png", "ppt/media/image6.png": "platte6.png",
       "ppt/media/media1.mp4": "Jokesch-App-Teaser.mp4"}
with zipfile.ZipFile("bearbeitbar.pptx") as a, zipfile.ZipFile("bearbeitbar-fertig.pptx", "w", zipfile.ZIP_DEFLATED) as b:
    for n in a.namelist():
        b.writestr(n, open(neu[n], "rb").read() if n in neu else a.read(n))
