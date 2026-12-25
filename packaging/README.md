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
