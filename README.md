<div align="center">
  <img src="https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Software/ayusos-development/icons/ayusos-software.svg" alt="Logotipo de AyusOS Software" width="100">

  <h1>AyusOS Software</h1>
  <p><strong>Instala, actualiza y mantén tu sistema desde un solo lugar.</strong></p>
  <p>
    <a href="https://ayusos-linux.transparentjet17.chatgpt.site">Web oficial</a> ·
    <a href="https://github.com/julioayusoalende-hue/AyusOS-Rolling">AyusOS Rolling</a> ·
    <a href="https://github.com/julioayusoalende-hue/AyusOS-Linux/wiki">Wiki y ayuda</a> ·
    <a href="https://github.com/julioayusoalende-hue/AyusOS-Software/tree/ayusos-development">Desarrollo</a>
  </p>
  <img alt="Estado: en desarrollo" src="https://img.shields.io/badge/estado-en%20desarrollo-orange">
  <img alt="Licencia GPL v3 o posterior" src="https://img.shields.io/badge/licencia-GPL--3.0%2B-blue">
</div>

## Nuestra visión

AyusOS Software es el proyecto de centro de software propio de **AyusOS Rolling**, nuestra distribución basada en Arch Linux que incorpora componentes de CachyOS y el escritorio KDE Plasma.

Queremos que disfrutar de una distribución rolling release no implique dominar la terminal, Pacman o los detalles internos del mantenimiento del sistema. La idea es reunir la instalación de aplicaciones, sus actualizaciones y las tareas habituales de mantenimiento en una interfaz sencilla, en español y pensada también para quienes llegan a Linux por primera vez.

## De dónde nace el proyecto

AyusOS Rolling ya cuenta con un centro de software derivado de CachyOS Package Installer y con **AyusOS Update**, su herramienta de actualización y mantenimiento. Ambas piezas han aportado funciones útiles; el siguiente paso es integrarlas en una experiencia coherente.

AyusOS Software nace como una bifurcación mantenida por el proyecto AyusOS de [CachyOS Package Installer](https://github.com/CachyOS/packageinstaller). Tomamos como base su versión 2.1.0, conservando el trabajo y la autoría de sus desarrolladores.

El objetivo es mantener una identidad, un código y un proceso de publicación propios. Las mejoras de CachyOS podrán incorporarse selectivamente, después de revisarlas y comprobar su compatibilidad; no se sustituirá automáticamente nuestro centro de software cada vez que el proyecto original se actualice.

La sencillez de uso de gestores gráficos como Pamac es una referencia para la experiencia que buscamos, no la base del código de AyusOS Software.

## Qué queremos conseguir

| Función | Objetivo |
| --- | --- |
| **Centro de aplicaciones** | Buscar, instalar, desinstalar y gestionar software desde una sola interfaz. |
| **Actualizaciones unificadas** | Reunir los paquetes del sistema, AUR y Flatpak y ofrecer una única propuesta de actualización. |
| **Mantenimiento sencillo** | Realizar las comprobaciones rutinarias en segundo plano, sin obligar al usuario a interpretar configuraciones de Pacman. |
| **Seguridad y transparencia** | Verificar las operaciones antes de ejecutarlas, respetar los permisos y las firmas, y avisar de los cambios realmente importantes. |
| **Recuperación y continuidad** | Integrar las herramientas de recuperación de AyusOS, incluida la gestión de instantáneas cuando esté configurada, y facilitar los reinicios necesarios. |
| **Integración con el escritorio** | Mantener el aviso de actualizaciones en la bandeja y el acceso desde AyusOS Control Center. |

## Así queremos que sea una actualización

1. AyusOS comprueba si hay novedades y muestra las actualizaciones disponibles.
2. El usuario abre AyusOS Software, consulta la propuesta y pulsa **Actualizar todo**.
3. El sistema realiza las comprobaciones de seguridad y aplica las operaciones autorizadas.
4. Si todo es correcto, informa del resultado. Si hay una incidencia real, explica qué sucede y ofrece una opción segura.

La confirmación ordinaria debe ser sencilla. Las excepciones, como cambios de permisos, recetas comunitarias que requieren revisión, conflictos de paquetes o reinicios del equipo, deben tratarse con claridad. Automatizar no significa aceptar cualquier cambio sin comprobarlo ni eliminar las posibilidades de recuperación.

## Estado actual del desarrollo

> **Proyecto en desarrollo.** El nuevo motor integrado todavía no sustituye al AyusOS Update de la versión estable. No es necesario reinstalar AyusOS Rolling ni instalar manualmente este fork.

Ya contamos con una primera vista común de actualizaciones, un empaquetado propio, la preparación de propuestas exactas de Pacman y pruebas reales del motor experimental de Flatpak de usuario. También se está trabajando en la validación de recetas AUR, en las comprobaciones previas y posteriores y en la migración del publicador.

Queda por completar y validar la transacción gráfica integral, incluidas las operaciones privilegiadas del sistema y su integración con la recuperación. Antes de plantear la publicación estable, se realizarán pruebas en instalaciones de AyusOS Rolling y se comprobará que las actualizaciones y la recuperación funcionan conjuntamente.

Puedes consultar el progreso en la [rama activa de desarrollo](https://github.com/julioayusoalende-hue/AyusOS-Software/tree/ayusos-development), las [pruebas automatizadas](https://github.com/julioayusoalende-hue/AyusOS-Software/actions) y el [documento técnico de integración y validación](https://github.com/julioayusoalende-hue/AyusOS-Software/blob/ayusos-development/docs/native-transaction.md).

## Descargas y ayuda

Si quieres utilizar AyusOS hoy, descarga la versión estable de [AyusOS Rolling](https://github.com/julioayusoalende-hue/AyusOS-Rolling#descargar-y-verificar-la-iso) y utiliza las herramientas que ya incluye. En la [wiki de AyusOS Linux](https://github.com/julioayusoalende-hue/AyusOS-Linux/wiki) encontrarás guías de instalación, configuración, mantenimiento y resolución de incidencias.

Si quieres contribuir al desarrollo, consulta la rama activa y comparte tus propuestas e incidencias en GitHub.

## Licencia y agradecimientos

AyusOS Software es software libre bajo la [licencia GNU GPL v3 o posterior](LICENSE). Reconocemos y agradecemos a los desarrolladores de [CachyOS Package Installer](https://github.com/CachyOS/packageinstaller), así como a las comunidades de Arch Linux, CachyOS, KDE, Qt y Flatpak. Conservamos la autoría, el historial y los [créditos y licencias de terceros](THIRD-PARTY.md).

La documentación técnica original de la base se encuentra en el [proyecto de origen (revisión 2.1.0)](https://github.com/CachyOS/packageinstaller/tree/f34155eedd484ac2036d4121345a243204abd446).

---

<div align="center">
  <strong>AyusOS Linux · Un sistema fácil de usar y fácil de mantener.</strong>
</div>
