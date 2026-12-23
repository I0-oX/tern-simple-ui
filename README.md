# Simple UI para Tern

Una vista sencilla para [Tern](https://github.com/stencil-hq/tern): botones con nombre, proyectos, archivos en pestañas y ningún detalle técnico a la vista. Pensada para quien quiere chatear con un asistente, no manejar un terminal.

![Un chat con dos archivos abiertos en pestañas, con el tema Windows 11](docs/captura.webp)

## Qué cambia

- **Barra lateral con nombres:** Nuevo chat, Proyectos, Archivos, Carly, Ajustes y Notificaciones.
- **Proyectos:** cada uno es una carpeta en `Documents/Projects` con sus chats y sus instrucciones. Los proyectos en los que no estás se contraen solos.
- **Chats anteriores:** se vuelven a abrir desde **Proyectos → Chats anteriores…**
- **Archivos en pestañas:** se abren al lado del chat, en el visor de Tern, con una pestaña por archivo.
- **Sin detalles técnicos:** los pasos del asistente, los tokens, git y las páginas avanzadas de Ajustes quedan ocultos.
- **Menos memoria:** los chats que llevan 30 minutos parados se duermen y se despiertan al escribir en ellos. Si el ordenador va justo, aparece el botón **Liberar memoria**.
- **Temas:** Windows 11, Claude y dsh, en oscuro y en claro.

Está en español y en inglés, según el idioma de Tern.

## Instalar

```sh
tern plugin install https://github.com/I0-oX/tern-simple-ui
```

Después, en Tern, pulsa `Ctrl+Shift+P` y elige **Usar la vista sencilla**. Esto cambia algunos ajustes de Tern: la distribución, las pestañas laterales, que los bloques nuevos sean chats y que los chats puedan dormirse.

### Temas

Los temas se copian aparte:

```sh
mkdir -p ~/.config/tern/themes
cp "$(tern plugin dir)"/simple-ui/themes/*.css ~/.config/tern/themes/
```

Se eligen en **Ajustes → Apariencia**, donde salen los primeros de la lista.

## Opciones

Se buscan por su nombre con `Ctrl+Shift+P`:

| Opción | Qué hace |
| --- | --- |
| Usar la vista sencilla | Coloca los botones y ajusta Tern |
| Mostrar u ocultar opciones técnicas | Recupera lo que esta vista esconde |
| Contraer o no los proyectos en los que no estás | Activado de serie |
| Dormir o no los chats parados | Activado de serie |
| Liberar memoria | Duerme ya los chats que no estás usando |

## Antes de usarlo

- Probado con Tern 1.0.2 en Linux. El aviso de poca memoria solo funciona en Linux.
- Dormir chats usa la hibernación de Tern, que es experimental. No se duermen el chat que estás viendo, los que están trabajando, los que tienen programas en marcha ni los que aún no tienen mensajes.

## Quitar

```sh
tern plugin remove simple-ui
```

Los ajustes que cambió la vista sencilla se quedan como están; puedes cambiarlos en Ajustes.
