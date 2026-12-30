# AyusOS Software: contrato del ejecutor gráfico de actualizaciones

**Estado: desarrollo aislado. No apto todavía para sustituir AyusOS Update estable.**

Objetivo: una propuesta verificable conjunta de repositorios, AUR y Flatpak;
una aceptación habitual. Las reparaciones, relecturas técnicas y limpieza
rutinaria seguras no deben convertirse en preguntas al usuario. Los cambios
de permisos, recetas comunitarias, firmas, retirada de paquetes, noticias
que requieren intervención, y reinicios/servicios se explicarán y pedirán
confirmación si corresponde.

## Candidata aislada de integración

La entrada de escritorio es `/usr/bin/cachyos-pi --updates`. Al entrar con
una lista vigente se prepara la propuesta sin instalar nada. «Actualizar todo»
autoriza la propuesta ordinaria. Polkit puede exigir autenticación de administrador.
No se automatizan respuestas a preguntas sobre cambios especiales.

`software-execute.py` se ejecuta como usuario. Mantiene `consulta.lock`,
repite la comprobación y conserva el orden sistema, Flatpak predeterminado y
Flatpak de usuario. Una discrepancia interrumpe las siguientes etapas. No hay
atomicidad entre orígenes. Tras un fallo hay que comprobar de nuevo qué se
instaló. Una receta AUR requiere revisión individual y queda fuera del lote.

`software-commit` solo recibe dos SHA-256, de propuesta y noticias. Antes de
instalar verifica Doctor, avisos, política de firmas y configuración resuelta.
El índice se valida tras refrescarlo, incluso si la caché desapareció por una
firma inválida. La propuesta queda vinculada a la configuración, el llavero
público y el inventario. Se ejecuta una actualización completa con libalpm,
bloqueo real y hooks del sistema. El rechazo tras refrescar puede dejar índices
nuevos. Se debe volver a preparar una actualización completa. No instalar
paquetes sueltos para resolverlo ni borrar db.lck.

### Descarga desde mirrors oficiales

Si un repositorio CachyOS reconocido tiene únicamente el CDN77 oficial
configurado, el ejecutor añade al final de su **handle local y temporal**
las alternativas HTTPS GEO y canonical de CachyOS. Solo después de validar
el plan exacto y los avisos; no cambian los índices que sirvieron el plan,
la prioridad de repositorios, la configuración, rutas de caché ni firmas.
Se respetan las listas ya ordenadas, CacheServer y servidores personalizados.
La alternativa canonical es de último recurso (no se descomenta la lista del
usuario, y el proveedor puede tener indisponibilidades puntuales).
Es el mismo `alpm_trans_commit` que descargará y validará los paquetes;
no se reintenta una transacción ni se seleccionan versiones alternativas.
Si se agotan los mirrors antes de descargar, la interfaz señala que no ha
comenzado la instalación y pide comprobar mirrors y preparar la propuesta
completa otra vez. Un error en la instalación o un hook no se da por resuelto
ni se reintenta automáticamente. Se muestra la causa ALPM y el código HTTP
cuando esté disponible, sin revelar URLs de servidores privados.

Referencias de mirrors: [lista oficial de CachyOS](https://github.com/CachyOS/CachyOS-PKGBUILDS/blob/master/cachyos-mirrorlist/cachyos-mirrorlist)
y [documentación de repositorios](https://github.com/CachyOS/linux-cachyos).


El revisor del fork escribe en el estado compartido de arch-update. Solo oculta
plantillas pacnew idénticas con contenido efectivo entre rutas admitidas.
Conserva las diferencias y las copias pacsave, limita el archivo a 128 entradas
y nunca modifica /etc. El historial rota a 256 KiB. Los avisos de reinicio
no ejecutan un reinicio. Una instantánea local no sustituye a una copia externa.

`packaging/prepare-distro-integration.py` genera parches para revisión.
Redirige el lanzador empleado por la bandeja y el del Centro de Control,
sin cambiar el comando de consulta ni el modo avanzado. Los parches no están
aplicados. La integración sigue necesitando el comprobador instalado y su
temporizador. Hay que validar la migración completa antes de sustituirlos.

## Estado de las piezas

- El fork parte de la versión upstream 2.1.0, commit revisado
  `f34155eedd484ac2036d4121345a243204abd446`. Recursos, staging y versiones
  propios; no hay sincronización automática ni publicación estable.
- El comprobador gráfico comparte estado con la bandeja de AyusOS Update.
  Las consultas fallidas, incompletas, bloqueadas o caducadas nunca significan
  «al día». La vista y el aviso se prueban en Xvfb.
- `ayusos-software-plan` prepara el plan real de libalpm no privilegiado en
  una base temporal de checkupdates. Registra el hash de la configuración
  resuelta, la versión local anterior, nombre, nueva versión, repositorio,
  arquitectura, SHA-256 de archivo, retiradas y preguntas de libalpm. No cambia
  paquetes ni autoriza su instalación.
- `ayusos-flatpak-plan` resuelve operaciones con la API de libflatpak. La
  vista previa se interrumpe antes de desplegar; para el flujo ordinario de
  **usuario y sistema predeterminado** se habilita un ejecutor restringido a un ID exacto que compara
  las operaciones en ready-pre-auth y ready, deniega cambios de permisos,
  repositorios nuevos, instalaciones adicionales o error, y verifica los
  commits efectivamente desplegados. Los demás modos aún no disponen de ese
  ejecutor.
- La identidad AUR exige la revisión explícita del checkout y sus dependencias
  mediante AurClient, coincidencia de versión, commit completo y hash de
  contenido/modos; una fuente VCS móvil se identifica por separado. El
  comprobador de PKGBUILD no certifica que el código sea inocuo.
- `ayusupdateflow.hpp` define las fases y reglas de parada; todavía no está
  conectado al ejecutor privilegiado final.

## Evidencia del laboratorio (25 de diciembre de 2026)

- [Ejecución 51773452674](https://github.com/julioayusoalende-hue/AyusOS-Software/actions/runs/51773452674), commit `00d0043bfc8aa9b47231b867fa59e05ff461c68a`: 35/35 pruebas, staging propio, interfaz Xvfb de tres fuentes y aviso, propuesta exacta Pacman contra repositorio firmado sin mutaciones.
- El laboratorio de Flatpak firmó e instaló una versión de prueba y verificó la actualización nativa de usuario al commit esperado, el rechazo de otro ID y el rechazo de una ampliación de permisos. La prueba gráfica de pulsar los botones no llegó a activar el preparador; se revisará la disposición de controles antes de considerar probado el recorrido completo.
- El generador de integración se comprobó contra copias de las ramas de publicación: no consulta ni descarga CachyOS Software, requiere un commit propio exacto y verifica dependencias y colisiones. No se aplicó a las ramas de producción; habrá que comprobar también que el fork conserva las traducciones y los ajustes de escritorio existentes.

## Barrera antes de ejecutar Pacman

El helper upstream `cachyos-pi-helper` ejecuta `pacman -Syu --noconfirm`;
su guardia de transacción impide retiradas imprevistas pero no equivale a
aceptar versiones/archivos concretos ni todas las preguntas posteriores.
El `Handle` upstream de libalpm se diseñó para vistas previas sin bloqueo,
no para un `alpm_trans_commit`: no basta con llamarlo para ejecutar. **No
promover ese camino de ejecución como si fuera el nuevo motor seguro.**

Criterios de auditoría independiente para el ejecutor y trabajo pendiente:

1. Definir un helper Polkit de verbos fijos y argumentos tipados, sin shell
   arbitrario, sin paths privilegiados elegidos por el proceso de GUI. La
   autorización normal de sistema debe limitarse al proceso de transacción.
2. Leer el `pacman-conf` resuelto como administrador. Conservar configuración
   y orden de repositorios, firmas, keyring, HookDir, LogFile, CacheDir,
   DownloadUser, arquitecturas, CheckSpace, IgnorePkg/Group, HoldPkg,
   AssumeInstalled, NoExtract/NoUpgrade, límites de descargas y sandbox.
   `ayusconfigcontract.hpp` registra las directivas y detecta desconocidas;
   no afirma que estén implementadas. Rechazar cualquier directiva relevante
   que el nuevo helper no soporte; el usuario puede acudir al actualizador
   existente. No rebajar ni modificar firmas. Revisar expresamente los
   ajustes efectivos de CachyOS (por ejemplo políticas Optional/TrustAll si
   están presentes) y las firmas de los paquetes reales.
3. Actualizar índices conforme a Pacman/libalpm y usar los mismos callbacks
   y parámetros de seguridad. Preparar la operación con un bloqueo de base
   **real**, no ALPM_TRANS_FLAG_NOLOCK. Recalcular la identidad bajo ese
   bloqueo usando la operación preparada, no una lista de la bandeja. Si
   difieren configuración, inventario, versiones, hashes, repositorios,
   retiradas o preguntas, abortar antes de commit y ofrecer una nueva
   propuesta. No borrar bloqueos ajenos. No usar noconfirm como mecanismo
   de resolución de preguntas desconocidas.
4. Para preguntas de libalpm, sólo permitir autorizaciones de categorías
   explícitas cuyos identificadores/paquetes aparezcan en la propuesta
   aceptada; rechazar las demás, incluyendo importaciones de claves,
   reemplazos, conflictos o cambios no vistos. Verificar los avisos activos
   de Arch y CachyOS antes de la operación. Mantener el comportamiento seguro
   si la noticia cambia o falla su consulta. No aceptar una noticia por título
   parcial: el preparador Arch registra identidad de contenido; la
   confirmación es explícita y vinculada a esa identidad; el preparador vuelve a consultar el contenido antes de guardar el acuse de usuario, bajo el bloqueo compartido. El futuro ejecutor deberá comprobar de nuevo en el momento oportuno y considerar todos los avisos relevantes no leídos, no sólo el último elemento del RSS.
5. Conservar hooks de Snapper, protección del último núcleo, comprobaciones
   Doctor, caché y firma. No cortar Pacman mientras la transacción está en
   curso. En cualquier salida, comprobar el estado, conservar el registro y
   detectar resultado parcial. No mostrar éxito mientras el estado no esté
   confirmado. Continuar AUR/Flatpak sólo si los pasos anteriores concluyen
   correctamente y el plan de esas fases sigue siendo el aceptado.
6. Reutilizar la lógica estable de mantenimiento posterior: historial,
   revisión segura de configuraciones, conservación de archivos y copias,
   aviso de reinicio y candidatos de servicios (excluir display managers,
   no reiniciar sin consentimiento y revalidar el bloqueo al ejecutar).
   No introducir sobrescrituras silenciosas de Pacman/DNS. El módulo unprivilegiado `software-postflight.py` prepara el resultado de integridad, el recuento de pendientes y la recomendación de reinicio utilizando el revisor del fork; servicios e instantáneas permanecen explícitamente sin verificar hasta conectar un helper privilegiado.

## Matriz de validación antes de plantear estable

- Repositorio firmado local en contenedor desechable: actualización normal,
  dependencia nueva, cambio de versión/hash entre propuesta y commit, cambios
  de mirror/clave, retirada inesperada, falta de espacio, error de red,
  lock ajeno, NoExtract, firma inválida, callback no reconocido, fallo
  parcial, limpieza y reapertura.
- Flatpak de usuario y de sistema, mismos ID en dos instalaciones,
  permisos normales y ampliados, runtime nuevo, remoto no firmado,
  descarga interrumpida, alcance distinto, comportamiento de Polkit.
- AUR: checkout cambiado o enlace externo, dep no revisada, SDK o versión
  alterada, VCS móvil, receta que necesita intervención, cancelación y
  firma/cierre de instalar paquete creado. No usar scripts AUR de prueba
  destructivos.
- AyusOS Rolling 2.0 instalado en VM (GRUB/ext4 y Limine/Btrfs/Snapper):
  migración desde el paquete estable firmado de ayusos-apps, preferencias y
  desktop ID conservados, integración con bandeja y Control Center,
  actualización gráfica completa, restauración real, reinicio de servicios
  y equipo confirmado, y volver a actualizar sin un bloqueo heredado.
- Publicador firmado: mantener la protección de versiones inmutables,
  sustituir los archivos upstream por el staging del fork con metadata
  propia, sin eliminar ayusos-apps ni producir colisiones ni usar recursos
  binarios ajenos. Confirmar las firmas y checksums, comparar el paquete
  anterior, probar actualización/reversión y solicitar autorización de
  publicación.

Referencias de API originales:
[checkupdates(8)](https://man.archlinux.org/man/checkupdates.8),
[pacman(8)](https://man.archlinux.org/man/pacman.8),
[libalpm](https://man.archlinux.org/man/libalpm.3),
[libflatpak](https://docs.flatpak.org/en/latest/libflatpak-api-reference.html).
