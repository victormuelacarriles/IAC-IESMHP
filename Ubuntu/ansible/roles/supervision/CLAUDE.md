# Rol `supervision`

Prepara un Ubuntu instalado para que el profesor pueda supervisarlo con
[`utilesUbuntuControl/Supervision`](../../../utilesUbuntuControl/Supervision/CLAUDE.md).
No captura ni deja nada en marcha: eso lo arranca el programa del profesor por SSH.

1. Paquetes `python3-pil` (WebP), `zenity` y `libnotify-bin` (avisos al alumno).
2. Extensión GNOME `iac-captura@iesmhp.local` en `/usr/share/gnome-shell/extensions/`,
   **sin activar**. La única copia está en `Ubuntu/ISO/26.04/`.
3. `/etc/tmpfiles.d/iac-capturas.conf`: borra a los 7 días las capturas de
   `/var/lib/iac-capturas` que nadie recogió.

⚠ GNOME solo ve una extensión nueva **al iniciar sesión**. Hasta que el alumno cierre
sesión y vuelva a entrar **una vez**, se captura por el portal: con destello y cada 30 s.
Sin este rol la supervisión funciona, pero siempre así.

```bash
bash roles.sh supervision SMRD
```
