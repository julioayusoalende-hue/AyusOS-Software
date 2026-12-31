<div align="center">
  <img src="https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Software/ayusos-development/icons/ayusos-software.svg" alt="Logotipo de AyusOS Software" width="100">

  <h1>AyusOS Software</h1>
  <p><strong>Instala, actualiza y mantén tu sistema desde un solo lugar.</strong></p>
  <p>
    <a href="https://julioayusoalende-hue.github.io/AyusOS-Linux/">Web oficial</a> ·
    <a href="https://github.com/julioayusoalende-hue/AyusOS-Rolling">AyusOS Rolling</a> ·
    <a href="https://github.com/julioayusoalende-hue/AyusOS-Linux/wiki">Wiki y ayuda</a> ·
    <a href="https://github.com/julioayusoalende-hue/AyusOS-Software/tree/ayusos-development">Desarrollo</a>
  </p>
  <img alt="Estado: estable 0.1.5" src="https://img.shields.io/badge/estado-estable%200.1.5-green">
  <img alt="Licencia GPL v3 o posterior" src="https://img.shields.io/badge/licencia-GPL--3.0%2B-blue">
</div>

## Nuestra visión

AyusOS Software es el proyecto de centro de software propio de **AyusOS Rolling**, nuestra distribución basada en Arch Linux que incorpora componentes de CachyOS y el escritorio KDE Plasma.

Queremos que disfrutar de una distribución rolling release no implique dominar la terminal, Pacman o los detalles internos del mantenimiento del sistema. La idea es reunir la instalación de aplicaciones, sus actualizaciones y las tareas habituales de mantenimiento en una interfaz sencilla, en español y pensada también para quienes llegan a Linux por primera vez.

## De dónde nace el proyecto

AyusOS Rolling contaba con un centro de software derivado de CachyOS Package Installer y con **AyusOS Update**. Desde la versión 0.1.1, AyusOS Software integra ambas experiencias en un único centro.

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

## Versión estable 0.1.5

> **Disponible en AyusOS Rolling mediante la actualización firmada del sistema.** No es necesario reinstalar ni instalar manualmente el fork.

La versión 0.1.1 completó la identidad visual de AyusOS y corrige los avisos de transición, incluido el modo avanzado del antiguo Update. Las tarjetas muestran Base para los repositorios nativos, y los detalles conservan el origen real. Reúne las actualizaciones de repositorios, AUR y Flatpak; conserva el historial y las preferencias de AyusOS Update en la migración, y ofrece un reinicio opcional. El comprobador de la bandeja consulta novedades cada tres horas por defecto, con intervalos configurables y recuperación de consultas vencidas tras volver a iniciar sesión. No instala actualizaciones sin consentimiento.

La versión 0.1.2 permite abrir Actualizaciones y realizar una búsqueda con un solo clic en el icono de la bandeja, sin consultas duplicadas ni instalación automática. Adopta el icono oficial de AyusOS Icons también con Papirus Teal y se integra con Centro de Control 1.0.0-12 o posterior. Tras actualizar, cierra y vuelve a iniciar sesión para cargar la nueva bandeja.

La versión 0.1.3 recupera automáticamente las descargas del CDN oficial de CachyOS usando alternativas HTTPS oficiales cuando corresponde, sin cambiar la configuración de Pacman. Las firmas y la propuesta exacta siguen siendo obligatorias. Si no puede descargar ningún paquete de la propuesta, se detiene antes de instalar y ofrece volver a comprobar; no reintenta transacciones ya iniciadas. [42 pruebas y laboratorio firmado](https://github.com/julioayusoalende-hue/AyusOS-Software/actions/runs/52808435225) · [Prueba real en Plasma](https://github.com/julioayusoalende-hue/AyusOS-Linux/actions/runs/52809502762).

La versión 0.1.4 añade una reparación guiada cuando no se puede descargar el índice de los repositorios oficiales, junto con el Centro de Control 1.0.0-13. Si aparece el aviso correspondiente, pulsa **Reparar servidores oficiales…** en AyusOS Software (o abre Centro de Control → **Reparar servidores oficiales…**). Pulsa **Comprobar → Revisar** y, si el servidor oficial está comentado, elige expresamente **Habilitar mirror.cachyos.org**; si se ofrece una nueva alternativa oficial, puedes elegir **Añadir alternativa verificada**. Confirma la operación y autorízala con tu contraseña. Se verifica la alternativa con los metadatos y un paquete firmado antes de cambiar la lista; se crea una copia de seguridad protegida en `/var/lib/ayusos/config-revisions`. Después, vuelve a comprobar las actualizaciones y revisa la nueva propuesta: no se instala nada automáticamente. También funciona cuando falta el índice local de sincronización, sin modificarlo durante la comprobación ni depender de una actualización parcial.

No cambia listas personalizadas u ordenadas por herramientas de clasificación, no fuerza propuestas pendientes `.pacnew` ni omite firmas. Si no puede validar una alternativa oficial y compatible, se detiene sin cambios. No corrige cualquier tipo de fallo de red o configuración. La cancelación no escribe cambios y, si falla la validación posterior, se restaura la configuración anterior.

[Prueba real de la reparación guiada y recuperación del índice en Plasma](https://github.com/julioayusoalende-hue/AyusOS-Linux/actions/runs/52847787043) · [Publicación firmada 0.1.4](https://github.com/julioayusoalende-hue/AyusOS-Rolling/actions/runs/52852848791) · [Actualización pública verificada](https://github.com/julioayusoalende-hue/AyusOS-Rolling/actions/runs/52853183649).

**Nueva versión 0.1.5 (disponible por Pacman).** Corrige el aviso falso «No se pudo confirmar la operación» al finalizar una actualización cuando el comprobador aún tiene una consulta o mantenimiento en curso. La revisión automática de reinicios espera hasta cinco minutos y vuelve a consultar únicamente el estado; nunca reintenta un reinicio ni una acción. Si la espera se prolonga, las recomendaciones quedan en **Reinicios pendientes** de la bandeja. Los errores reales siguen mostrando su aviso y los reinicios de equipo o servicios continúan siendo voluntarios. La compilación Release elimina información de depuración innecesaria y libera unos 175 MiB de espacio al actualizar desde el paquete anterior. La ISO Rolling 2.5 publicada no se ha sustituido: basta con actualizar el sistema.

[Prueba real de actualización y revisión de reinicios en Plasma](https://github.com/julioayusoalende-hue/AyusOS-Linux/actions/runs/53024559158) · [Paquete Release y 42 pruebas](https://github.com/julioayusoalende-hue/AyusOS-Linux/actions/runs/53015106245) · [Publicación firmada 0.1.5](https://github.com/julioayusoalende-hue/AyusOS-Rolling/actions/runs/53028170040) · [Actualización pública verificada](https://github.com/julioayusoalende-hue/AyusOS-Rolling/actions/runs/53028463587) · [Código exacto](https://github.com/julioayusoalende-hue/AyusOS-Software/tree/ebe14e3681a672ed9440ea39f7a98df0ad777fee).

El apartado Mantenimiento separa la limpieza de caché, las dependencias huérfanas y los componentes Flatpak sin uso de la actualización normal. Se mantiene la revisión de recetas AUR cuando procede, la comprobación de firmas y espacio, la confirmación de las intervenciones sensibles y el aplazamiento voluntario de reinicios de equipo o servicios compatibles.

El código está fijado a una revisión propia y las actualizaciones de CachyOS Package Installer no sustituyen nuestro fork directamente. Se incorporarán solo mejoras revisadas y compatibles.

[Compilación y pruebas de la 0.1.2](https://github.com/julioayusoalende-hue/AyusOS-Rolling/actions/runs/52290297860) · [Prueba real en Plasma Wayland](https://github.com/julioayusoalende-hue/AyusOS-Linux/actions/runs/52290334477) · [Migración y recuperación en Wayland](https://github.com/julioayusoalende-hue/AyusOS-Rolling/actions/runs/52037959165) · [Publicación firmada 0.1.3](https://github.com/julioayusoalende-hue/AyusOS-Rolling/actions/runs/52816308590) · [Actualización pública 0.1.3](https://github.com/julioayusoalende-hue/AyusOS-Rolling/actions/runs/52816639572) · [Código exacto de la versión estable 0.1.4](https://github.com/julioayusoalende-hue/AyusOS-Software/tree/834321c7cf70277efcacb801f5830805a9855132).

## Descargas y ayuda

Si quieres utilizar AyusOS hoy, descarga la versión estable de [AyusOS Rolling](https://github.com/julioayusoalende-hue/AyusOS-Rolling#descargar-y-verificar-la-iso) y actualiza el sistema instalado una vez (desde AyusOS Update si aún aparece, o mediante `sudo pacman -Syu`). Después utiliza AyusOS Software. En la [wiki de AyusOS Linux](https://github.com/julioayusoalende-hue/AyusOS-Linux/wiki) encontrarás guías de instalación, configuración, mantenimiento y resolución de incidencias.

Si quieres contribuir al desarrollo, consulta la rama activa y comparte tus propuestas e incidencias en GitHub.

## Licencia y agradecimientos

AyusOS Software es software libre bajo la [licencia GNU GPL v3 o posterior](LICENSE). Reconocemos y agradecemos a los desarrolladores de [CachyOS Package Installer](https://github.com/CachyOS/packageinstaller), así como a las comunidades de Arch Linux, CachyOS, KDE, Qt y Flatpak. Conservamos la autoría, el historial y los [créditos y licencias de terceros](THIRD-PARTY.md).

La documentación técnica original de la base se encuentra en el [proyecto de origen (revisión 2.1.0)](https://github.com/CachyOS/packageinstaller/tree/f34155eedd484ac2036d4121345a243204abd446).

---

<div align="center">
  <strong>AyusOS Linux · Un sistema fácil de usar y fácil de mantener.</strong>
</div>
