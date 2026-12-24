# devTabs

Tiling para macOS con pestañas al estilo de Pop!_OS y modo acordeón.

## Atajos

| Atajo | Acción |
|---|---|
| `Control + Comando + ← ↓ ↑ →` | Mover el foco. Dentro de un stack, `←` `→` cambian de pestaña |
| `Control + Comando + Shift + ← ↓ ↑ →` | Mover la ventana: intercambiarla con la vecina o meterla en el stack vecino. Dentro de un stack, `←` `→` corren la pestaña y desde la primera o la última la sacan |
| `Control + Comando + S` | Juntar todas las ventanas del workspace en un stack, o separarlas |
| `Control + Comando + A` | Pasar el stack de pestañas a acordeón, o volver |
| `Control + Comando + O` | Cambiar la orientación de la división |
| `Control + Comando + +` / `-` | Agrandar o achicar el hueco |
| `Control + Comando + G` | Hacer flotar la ventana (centrada y adelante), o devolverla a su lugar. Las de tamaño fijo, como Ajustes del Sistema, flotan solas |
| `Control + Comando + Y` | Prender o apagar el tiling del workspace actual. Al prenderlo, avisa si hay ventanas flotando, que no se acomodan |
| `Control + Comando + Z` | Zoom temporal: la ventana ocupa todo el monitor; otra vez, vuelve a su lugar |

Un punto naranja en una pestaña de atrás avisa que su ventana cambió de título (por ejemplo, terminó una tarea) desde la última vez que la miraste.

## Con el mouse

- **Clic en una pestaña**: la activa.
- **Arrastrar una pestaña sobre otra**: la lleva a esa posición.
- **Arrastrar el borde entre dos ventanas**: cambia sus tamaños.
- **Arrastrar el borde de la ventana de adelante en un acordeón**: ajusta cuánto se ve de las de atrás. El ancho elegido queda para los próximos acordeones.
- **Soltar una ventana en otro monitor**: pasa a acomodarse ahí.

## Al reabrir

Vuelven los stacks, los acordeones, los tamaños y las ventanas flotantes de todo lo que siga abierto.

Después de reiniciar la Mac o cerrar sesión, cada ventana vuelve a su lugar: el mismo escritorio de su monitor, su stack o acordeón, o flotando. devTabs espera a que macOS termine de reabrir las apps y abre las que falten. Las ventanas que conservan el título van a su lugar enseguida, aunque macOS las haya reabierto en otro escritorio. Las que volvieron con otro se reparten cuando las apps terminan de abrirse, menos de un minuto después: primero por una palabra en común, después por el escritorio donde aparecieron y al final por descarte. Las que se abren pasados los primeros minutos entran como nuevas. Funciona mejor si devTabs se abre al iniciar sesión (opción «Abrir al iniciar sesión» del menú).

Al despertar la Mac o reconectar un monitor, cada workspace conserva sus stacks y acordeones.

## Menú

En el ícono de la barra de menú: prender o apagar el tiling, reacomodar, separación entre ventanas, la lista de atajos, abrir al iniciar sesión, registrar actividad y salir.

## Distribución libre

Para una distribución que no entra en el tiling (ventanas encimadas, de cualquier tamaño), apagá el tiling de ese workspace con `Control + Comando + Y` y acomodalas a mano. devTabs recuerda el lugar, el tamaño y el orden de cada una, y también los de las flotantes: vuelven así después de un reinicio, o con «Reacomodar» si un cambio de monitores las desordenó. Si una app se cierra y se vuelve a abrir antes de 5 minutos, sus ventanas flotantes vuelven a su lugar, siempre que tengan el mismo título.

## Bitácora de actividad

Con «Registrar actividad» prendido (viene así), devTabs anota cada acción en `~/Library/Logs/devTabs/actividad-<día>.jsonl`: qué pasó, quién lo originó (atajo, mouse, menú, macOS o devTabs), la ventana y cómo cambió la distribución. Incluye títulos de ventanas, también los de ventanas privadas. No sale de la Mac y se borra a los 14 días.

```sh
scripts/analizar-actividad.py            # los últimos 7 días
scripts/analizar-actividad.py --dias 1
```

## Instalar

```sh
scripts/build-app.sh
open build/devTabs.app
```

La primera vez pide el permiso de Accesibilidad. No usarlo junto con otro gestor de ventanas.
