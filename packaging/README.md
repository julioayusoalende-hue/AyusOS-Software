# Empaquetado de AyusOS Software

El centro se compila íntegramente desde el commit fijado del fork, no desde un
archivo binario de CachyOS. El publicador deberá compilar con:
 
```bash
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX:PATH=/usr -DCMAKE_INSTALL_LIBDIR:PATH=lib -DBUILD_TESTING=ON
cmake --build build
ctest --test-dir build --output-on-failure --no-tests=error
bash packaging/stage.sh build stage
```

El directorio `stage/` contiene ejecutables, interfaz, traducciones incluidas
en la compilación, iconos, política de Polkit, metadatos y licencias propios.
`stage.runtime.tsv` especifica dependencias directas y opcionales; `stage.version.tsv` separa la versión propia de la compatibilidad con el proveedor histórico. Se validará
también la resolución de ABI por makepkg y la compatibilidad con Qt/libalpm.

**Migración pendiente:** en la distribución actual `ayusos-apps` posee los
archivos históricos de CachyOS Package Installer. No debe instalarse un
paquete experimental superpuesto ni eliminarse `ayusos-apps` para resolver
colisiones. Se mantendrán de momento el identificador de escritorio,
ejecutables y almacenamiento QSettings para preservar las preferencias.
La integración del publicador quitará el antiguo archivo upstream de su
lista de entradas, instalará este staging en su lugar y conservará la
relación de proveedor del paquete mediante una versión fijada. Probará
primero coexistencia, migración, actualización y rollback desde la versión
estable, sin publicar durante el desarrollo.

El actualizador de AyusOS Update sigue siendo la alternativa estable hasta
completar y probar la actualización gráfica; el staging experimental no
modifica sus archivos.

## Preparar el cambio del publicador (sin modificar las ramas)

El generador `prepare-distro-integration.py` produce dos parches revisables
para los commits de AyusOS-Linux y AyusOS-Rolling fijados en su código. Exige
checkouts limpios y exactos, no los modifica; escribirá únicamente los
parches y un registro de entradas en el directorio de salida.

```bash
python3 packaging/prepare-distro-integration.py \
  --source /ruta/al/checkout-de-AyusOS-Linux \
  --rolling /ruta/al/checkout-de-AyusOS-Rolling \
  --fork-sha COMMIT_FORK_VALIDADO \
  --out /ruta/nueva/de/parches
```

El parche omite el paquete binario de CachyOS durante la construcción,
compila el fork fijado, valida su staging y metadatos propios, impide
colisiones de archivos y añade Flatpak a las entradas ABI del publicador.
Conserva las pruebas de migración desde el software histórico. Los parches
se han generado y aplicado únicamente a copias de los archivos fijados,
con sintaxis Bash/YAML, pin de origen y rechazo de colisión comprobados.
No se han aplicado en ninguna rama estable ni se han construido paquetes
estables con ellos. El publicador firmado requiere aún la matriz de
regresión e instalación completa del contrato de transacción.

Las dependencias C++ descargadas por CPM se fijan en revisiones completas de Git, registradas en `source-pins.tsv`. Los cambios de esas revisiones y de ABI del sistema se validarán en CI; no se sigue automáticamente una etiqueta que pueda moverse.
