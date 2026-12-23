# Modelo de evaluación

Árbol de evaluación (`Sources/Engine/`) y motor de cálculo (`Sources/Engine/Calculation.swift`),
validados contra las 9 guías de `guide/` (extraídas en `guide/extracted/*.json`, construidas en
Swift en `Sources/Engine/ReferenceSubjects.swift`). Hay una UI mínima en SwiftUI
(`App/Sources/SubjectListView.swift`) que lo deja ver funcionando — ver "Qué falta" al final para
lo que sigue sin existir.

## Tipos

Siguen los 5 nodos de `guide/proyect.md` §4, como un `indirect enum Node` con un caso por tipo:

- **`Grade`**: nota introducida por el usuario, con su escala, `minimum` y `recovery` opcionales.
- **`Group`**: combina hijos (`WeightedChild`) con media ponderada, suma, máx, mín o mejores N de M.
- **`Alternatives`**: varias ramas (`Branch`), cada una con una condición opcional; se escoge una.
- **`Bonus`**: puntos que se suman al padre, con un tope.
- **`Requirement`**: condición sin nota que bloquea el aprobado (p. ej. asistencia mínima).

`Minimum` (umbral + consecuencia: `doesNotAverage` / `capAt` / `fails` / `voids` / `sendsToExtraordinary` / `weightGoesTo` / `everythingGoesTo`) y `Recovery` viven como
reglas en cualquier nodo, no como tipos de nodo propios — así lo describe el brief.

## Decisión: nodo `Formula` con `Expression` (no estaba en el brief)

Estadística y Matemática Discreta no encajan en `Group`/`Alternatives`: el peso del examen final
varía de forma **continua** según otra nota (p. ej. `P + C + 0.1 * (8 - C) * F`), no es una elección
discreta entre esquemas fijos. Añadí un sexto caso, `Formula`, en vez de forzar la guía a encajar
en `Alternatives` (que es justo lo que el brief pide no hacer).

La primera versión guardaba la fórmula como texto sin evaluar — una laguna marcada, no una
solución. Ya tiene una segunda vuelta: `expression` es ahora un `Expression`
(`Sources/Engine/Expression.swift`), un árbol aritmético (`+ - * / min max` y un condicional
`ifGreaterOrEqual`) con un método `evaluate(_:)` que sí calcula un número dado los valores de sus
variables. `Tests/EngineTests/{Estadistica,MatematicaDiscreta}Tests.swift` lo comprueban contra
ejemplos calculados a mano de las dos guías, incluidas las dos ramas del condicional.

El caso de Matemática Discreta (`F = N si E >= 4, si no min(N, 4.5)`) se resuelve entero dentro del
mismo `Expression`, con `ifGreaterOrEqual` representando la condición sobre `E` directamente. La
primera versión de este documento proponía en cambio un `Minimum(threshold: 4, consequence:
.capAt(4.5))` normal en la variable `E`, aprovechando que encajaba con el patrón de la sección 4.
Lo descarté al tener `Expression`: la condición ya vive en la fórmula, así que un `Minimum` aparte
con el mismo efecto sería una segunda fuente de verdad para la misma regla. `Formula.minimum` queda
para el umbral de aprobado sobre el resultado ya calculado (`F >= 5`), el mismo papel que
`Group.minimum`, no para lógica que ya está dentro de la expresión.

## Motor de cálculo (`Calculation.swift`)

Implementa el §5 del brief sobre el árbol `Node` directamente, sin un tipo "`Subject` con notas"
aparte:

- **`Node.evaluate(_:pendingFraction:)`**: el valor de un nodo dadas las notas ya introducidas
  (`[String: Double]`, por nombre de hoja) y una fracción `0...1` de su propia escala para
  cualquier hoja sin nota — `0` da el peor caso (como si lo pendiente sacara un 0), `1` el mejor.
  Es monótona en `pendingFraction` por construcción (toda combinación es una suma de pesos no
  negativos), comprobado explícitamente en `CalculationTests` con una muestra en `[0, 1]` sobre
  todas las asignaturas de referencia — es la propiedad que pide el brief para poder buscar binariamente.
- **`Node.neededFraction(_:target:)`**: búsqueda binaria sobre esa fracción para encontrar la nota
  necesaria — "la misma nota en todos los pendientes", tal como describe el brief para esta
  primera versión (fijar solo algunas y resolver el resto queda para el simulador, más adelante).
- **`Node.status(_:)`**: `guaranteed` / `possible` / `impossible`, comparando el peor y el mejor
  caso contra `minimumThreshold` (el `Minimum` del nodo, o 5 por defecto).
- **`Node.scaleMax`**: casi siempre 10, salvo un `Group` con `combination: .sum` cuyas hijas no
  cubren toda la escala — su propio máximo queda en `Σ pesos * 10`, para que al ponderarlo un
  `Group` ancestro dé el porcentaje correcto. Así es como "Solución de problemas" (dos pruebas al
  20% cada una, es decir 40% del total) encaja sin inventar un tipo de nodo nuevo.

**Mínimos que suspenden** (`Node.meetsMinimums`): un `Minimum` con consecuencia `.fails` en
cualquier parte (p. ej. "al menos un 40 % del examen para aprobar", Sistemas Operativos) bloquea el
aprobado aunque la media llegue al 5. Entra en `status` y en `neededFraction`: la nota necesaria es
la que alcanza la media *y* todos esos mínimos. Es monótono igual que `evaluate`, así que comparte la
misma búsqueda binaria. El modelo ya lo expresaba desde el principio; el motor no lo comprobaba hasta
que la cuarta guía lo hizo necesario — con un 10 en prácticas y un 3,8 en el examen decía "Aprobada".
**Mínimos con tope** (`capAt`): si una parte no llega a su mínimo y la consecuencia es un tope, la
nota final se limita a ese valor — "si no llegas a un 4, la nota final no pasa de 4,5"
(Diseño Software) o "de 4,9" (Informática Básica). Se aplica dentro de `evaluate`, porque cambia el
número que se ve y no solo el aprobado. Desde que el editor permite mínimos en cualquier sección, el
tope sube desde cualquier nivel (no solo desde un hijo directo): `evaluate` calcula el valor sin topes
(`rawValue`) y le aplica los topes de todo lo que cuelga del nodo. También es monótono: subir esa
parte por encima de su mínimo solo puede levantar el tope. Lo pidió la segunda tanda de guías.

**Dependencias entre secciones** (oct 2026): cada sección del editor tiene una "Nota mínima"
opcional (sobre su propia escala) y, si la hay, una "Consecuencia" — las cinco de
`Minimum.Consequence`:

| Consecuencia | En el editor | Qué hace |
|---|---|---|
| `fails` | Suspendes la asignatura | No apruebas aunque la media llegue (`meetsMinimums`) |
| `capAt(x)` | Limita la nota final (+ "Nota tope") | La nota final no pasa de `x` |
| `voids` | Se anula la sección | La sección cuenta como un 0 en su padre |
| `doesNotAverage` | No hace media | La sección sale de la media de su padre y las demás se reparten su peso |
| `sendsToExtraordinary` | Vas a la extraordinaria | Suspendes la ordinaria; en la extraordinaria ese mínimo ya no cuenta (`Node.forExtraordinary`) y las notas de esa sección no se arrastran (`leavesSentToExtraordinary`), hay que repetirla |
| `weightGoesTo(id)` | Su peso pasa a otra sección | La sección deja de contar y todo su peso se suma al de la sección `id`, a su lado |
| `everythingGoesTo(id)` | Todo depende de otra sección | La nota del padre sale solo de la sección `id`; las demás dejan de contar |

`WeightedChild.absorbedBy` («Lo que falte lo absorbe») no necesita mínimo: con un 7, la sección se
queda el 70 % de su peso y el 30 % restante va por la nota de la otra sección. Es la forma sin
fórmula de «se consolida hasta un 20 % y lo que no, pasa al examen». Estas tres reglas solo actúan
en medias ponderadas y sumas, en una sola pasada (lo recibido no se reenvía, así que dos secciones
que se apuntan entre sí no dan vueltas) y las ignora el motor si la sección de destino ya no está.
`asFormula()` las escribe en la fórmula, y `weightGoesTo` y `everythingGoesTo` no son monótonas, igual
que `doesNotAverage`.

`fails`, `capAt` y `sendsToExtraordinary` actúan sobre la asignatura; `voids` y `doesNotAverage`
solo sobre la sección dentro de su padre (en una fórmula, la variable vale 0). El umbral se compara
siempre con el valor sin topes de la sección. Ojo: `doesNotAverage` no es monótono (pasar justo del
mínimo puede bajar la media al volver a contar la sección), así que la nota necesaria de
`neededFraction` es orientativa con él. Pendiente: que en la extraordinaria todo pondere distinto
(hace falta un árbol propio por convocatoria) y notas que solo se guardan si superan un mínimo.

No está wireado: `Requirement` (sin valor numérico, no bloquea nada todavía) ni ninguna condición
real en `Alternatives` (usa la rama por defecto o la primera) — ninguna de las guías de
referencia lo necesita aún, igual que con `Formula` antes de que `Expression` existiera.

## Estructura de la app

Un `TabView` con cuatro pestañas: **Calendario**, **Asignaturas**, **Expediente** y **Ajustes**.
Calendario va a la izquierda del todo, pero la app abre en Asignaturas (`TabView(selection:)`).
El "Hoy" del brief (§10) queda cubierto de momento por el Calendario.

La app se declara en español (`CFBundleDevelopmentRegion` y `developmentLanguage: es`), para que
los componentes del sistema (calendario, selectores de fecha) no caigan al inglés.

### Calendario (`CalendarView.swift`)

- **Arriba**, el calendario mensual nativo de iOS (`UICalendarView`, envuelto porque SwiftUI no
  tiene uno que pueda marcar días), con un punto naranja en cada día con entrega o examen.
- **Debajo**, la lista de próximas entregas. Si tocas un día, solo las de ese día ("Ver todas"
  vuelve a la lista completa).
- **Cada fila**: fecha, parte y asignatura, y a la derecha la nota si ya está puesta o cuánto falta
  ("Mañana", "En 5 días", "Hace 2 días" en rojo). Al tocarla se abre la asignatura.

Los días se comparan con un tipo propio (`CalendarDay`: año, mes, día), no con `DateComponents`:
los que devuelve UIKit y los construidos desde un `Date` son iguales pero pueden tener un hash
distinto, y los puntos aparecían o no según la ejecución. Comprobado en tres ejecuciones seguidas.

### Fechas en las partes

`Grade` gana una `date` opcional en `Engine`: es la "fecha" que el brief pone en cada nodo (§6),
y así va pegada a su nota (si la renombras o la mueves, la fecha va con ella). El cálculo no la
usa. Solo las notas llevan fecha, no los grupos: lo que se entrega o se examina es una nota
concreta. Un test comprueba que un `library.json` guardado antes (sin fechas) sigue cargando.

En el editor, cada nota tiene "Fecha de entrega o examen": desactivada por defecto, y al activarla
empieza en hoy a las 23:59 (la hora típica de una entrega). En el detalle se ve debajo del nombre.

### Inicio (`HomeView.swift`)

- **Selector de curso** como fila de cápsulas bajo el título grande (el nombre del curso). Antes
  estaba en el menú del título (`toolbarTitleMenu`), pero la flecha apenas se ve y no se
  descubría. El curso elegido se recuerda por dispositivo (`@AppStorage`).
- **Resumen del curso** ("Cómo va el curso"): cuántas asignaturas están aprobadas, en juego y no
  llegan.
- **Una tarjeta por asignatura**: nombre grande, la nota actual (peor caso, lo ya asegurado, "—"
  si no hay ninguna nota, con "de 10" debajo), una
  barra 0–10 (relleno sólido hasta lo asegurado, tenue hasta el mejor caso, marca en el umbral) y
  una línea de estado ("Aprobada", "Necesitas un X en lo que falta"…). Debajo del nombre, la
  convocatoria y la fecha del examen cuando aportan algo (extraordinaria, o examen con fecha). Sin
  créditos ni "x de y notas": Miguel los vio como ruido.
- **Editar** cada asignatura deslizando la tarjeta o con pulsación larga; el pie de la lista lo
  dice, porque un gesto oculto no se descubre solo.

Los cursos de ejemplo agrupan las asignaturas según el curso que indica su guía: 1.º (Estadística,
Matemática Discreta, Álgebra, Administración y Gestión de Organizaciones, Informática Básica) y 2.º
(Estructura de Computadores, Sistemas Operativos, Diseño Software, Paradigmas de Programación). Añadir asignaturas o cursos todavía no
existe, a propósito.

### Editor de asignatura (`SubjectEditorView.swift`) — la parte modular

Una hoja con borrador ("Cancelar"/"Guardar"); la biblioteca solo cambia al guardar.

- **Asignatura**: nombre, créditos, nota para aprobar (el `Minimum` del nodo raíz).
- **Grupos**: cómo se combinan (media ponderada, suma, la mejor, la peor, las mejores N) y sus
  partes, cada una con nombre, peso en % y escala. Cada forma de combinar se explica en el pie.
  Una parte nueva se lleva el peso que falte para el 100 % (antes empezaba en 0 %), y el pie avisa
  en naranja si los pesos no suman 100 % o confirma en verde si sí. Se añaden partes (nota o grupo)
  y se borran deslizando. Un grupo dentro de otro se edita igual, de forma recursiva.
- **Fórmulas** (Estadística, Matemática Discreta): se muestra la fórmula legible y se editan sus
  variables (nombre y escala), pero no la fórmula — editar un `Expression` desde la UI es un
  problema de diseño aparte.
- **Renombrar una nota mueve su calificación guardada** con ella; las calificaciones de partes
  borradas se descartan al guardar. Dos notas con el mismo nombre bloquean el guardado (las notas
  se guardan por nombre de hoja).

Para poder listar, borrar y editar partes sin identificarlas por su nombre (que es editable),
`WeightedChild` gana un `id: UUID` en `Engine`. Es el único cambio de modelo que pidió el editor.

### Asignatura (`SubjectDetailView.swift`)

Rehecha como tarjetas (antes era un `Form` que parecía la app de Ajustes y era incómoda de rellenar):

- **Nombre** en grande y **selector Ordinaria / Extraordinaria**. Abre en la convocatoria activa
  (la extraordinaria en cuanto tenga alguna nota).
- **Resumen**: "Llevas asegurado X / 10", estado (Aprobada / En juego / No llega / Sin notas),
  barra de rango con leyenda (asegurado, hasta dónde puede llegar, con cuánto se aprueba) y una
  frase de conclusión en el color del estado: la media que hace falta en lo pendiente, que ya está
  aprobada o que ya no llega.
- **Pista inicial** mientras no hay ninguna nota: qué hacer en la pantalla y qué devuelve la app.
- **Examen de esa convocatoria**: fecha y hora, cuánto falta ("En 40 días"), y sale en el Calendario.
- **"Tus notas"**: encabezado con la instrucción (tocar una casilla, lo vacío cuenta como
  pendiente). Las casillas miden 44 pt de alto, se resaltan al escribir en ellas y el "sobre" es
  una casilla visible, no un número suelto tras una barra.
- **Una tarjeta por parte**: nombre, peso y los puntos que aporta de los que puede dar ("1,6 / 2").
  La entrada depende de cómo se pone la nota:
  - **Nota**: valor y "sobre".
  - **Porcentaje**: "85 %".
  - **Letras**: botones A B C…
  - **Grupo de 4 o más notas sueltas** (p. ej. 10 pruebas de prácticas): cuadrícula compacta de
    casillas ("P1", "P2"…), no una lista.
  - **Otros grupos**: filas con nombre.
- **Fórmulas**: una tarjeta por variable y la fórmula legible debajo.

### Convocatorias: ordinaria y extraordinaria

Cada asignatura guarda las notas de las dos convocatorias por separado (`entries` y
`extraordinaryEntries` en `SubjectRecord`, más la fecha del examen de cada una). Es la "Calificación
separada del nodo, por convocatoria" del brief (§6), en versión JSON.

La extraordinaria usa la misma estructura que la ordinaria, y la `recovery` de cada nota decide qué
pasa:

- **Se guarda** (`notRecoverable`, `savedForExtraordinary`, `savedForNextYear`,
  `partiallyRecoverableInFinal`): aparece ya puesta con la nota de la ordinaria ("De la ordinaria").
  Si la cambias, se guarda como nota de la extraordinaria, y "Volver a la de la ordinaria" la
  deshace.
- **Se repite** (sin `recovery` o `recoverableInExtraordinary`, lo normal en un examen): empieza vacía.

En el editor es un único interruptor por nota: "Se guarda para la extraordinaria". Al ajustar las
asignaturas de ejemplo, Estructura de Computadores pasa a tener las prácticas no recuperables e
Informática Básica las conserva, como dicen sus guías.

Limitación conocida: no hay una estructura distinta para la extraordinaria. Una guía que cambia los
pesos en la extraordinaria (Estructura de Computadores: examen al 80 %) queda aproximada. Tener dos
árboles por asignatura complicaría bastante el editor y todavía no compensa.

### Formas de poner una nota (`Grade.inputStyle`)

`Grade` gana un `inputStyle` opcional en `Engine`: nota (por defecto), porcentaje o letras con su
equivalencia sobre 10. Es la "escala" que el brief pone en cada nodo (§4/§6); el motor no la usa,
porque la app convierte lo que escribes (`GradeEntry`) a la escala del nodo antes de calcular. Un
porcentaje se guarda sobre 100, y una letra como su valor sobre 10 junto a la letra, para volver a
mostrarla. Equivalencia por defecto: A 10, B 7,5, C 5, D 2,5, E 0, editable por nota en el editor.
Cada letra tiene un `id` estable para poder editar la tabla sin identificar filas por su contenido.

En el editor también se pueden añadir **varias notas de golpe** ("10 notas" → Prueba 1…10, con el
mismo peso), pensado para prácticas con muchas pruebas cortas.

### Nota sobre otra escala: `GradeEntry` (valor + "sobre cuánto")

Un profesor puede dar una nota sobre una escala distinta a la del nodo del modelo (p. ej. sobre 2
en vez de sobre 10). Cada entrada guarda `{ value, outOf, letter? }` y `SubjectProgress` la convierte a la
escala del nodo (`value / outOf * node.scaleMax`) antes de pasársela al motor — el motor sigue
viendo solo `[String: Double]` en su propia escala. Cuando el "sobre" no coincide con el del nodo,
la fila muestra la conversión ("= 7,5/10").

### Expediente (`RecordView.swift`) y Ajustes (`SettingsView.swift`)

- **Expediente**: media ponderada por créditos (brief §2) de las asignaturas con todas las notas
  puestas, créditos superados, y cada asignatura por curso con su nota final o "En curso".
- **Ajustes**: borrar todas las notas, restaurar las asignaturas de ejemplo (con confirmación) y
  la versión.

### Estado y persistencia: `Library.swift`, un puente antes de SwiftData

Cursos, asignaturas (árbol editable) y notas viven en un `Library` (`@Observable`, inyectado por
entorno) y se guardan en un único JSON en Application Support. Todos los tipos de `Engine` son
`Codable`, con un test que comprueba que las asignaturas de referencia sobreviven a la ida y vuelta por JSON.
Toda mutación pasa por un método de `Library`, así que solo hay un sitio que guarda.

Sustituye al `UserDefaults` de antes, que solo guardaba notas: al poder editar la estructura, hay
que guardar también el árbol. La primera vez migra las notas que hubiera en `UserDefaults`.

El fichero recuerda qué asignaturas de ejemplo ya se ofrecieron (`offeredExamples`). Así, una
asignatura de referencia nueva (Sistemas Operativos y luego otras cinco) llega sola a una instalación existente, sin
tocar sus notas ni sus cambios, y sin volver a meter una que ya estaba. Los ficheros del formato
anterior (una lista de cursos sin más) se siguen leyendo: se da por ofrecido lo que contienen.
Comprobado en el simulador con un fichero antiguo con notas.

Sigue siendo provisional: el brief tiene pensado un modelo SwiftData (§6, con CloudKit). Todavía no
compensa construirlo — no existen asignaturas creadas por un usuario, solo las 3 de ejemplo.
`SubjectProgress` junta lo que el motor dice de una asignatura y lo usan las tres pantallas.

### Verificación

Comprobado con capturas en el simulador: la pantalla de asignatura nueva (ordinaria con cuadrícula
de 10 pruebas, letras y porcentaje; extraordinaria con notas que pasan de la ordinaria), el editor
de letras, inicio (con selector de curso y pestañas), editores,
Expediente, Ajustes, Calendario con fechas de ejemplo (también en oscuro), la fecha en el editor de
una parte y en el detalle. Como en este entorno no se puede tocar el simulador, las pantallas que no
son la inicial se abrieron con un selector temporal por variable de entorno, que se quitó después.
Lo que no se ha podido probar es la interacción: abrir el menú de curso, deslizar para editar,
guardar un cambio y escribir notas.

## Guías de referencia

9 guías, todas del Grado en Ingeniería Informática de la UDC salvo Matemática Discreta (Grado en
Ciencia e Ingeniería de Datos). Cada una tiene su PDF en `guide/`, su extracción en
`guide/extracted/` citando el texto original y su árbol en `ReferenceSubjects.swift`, con tests.

| Guía | Forma | Qué aportó al modelo |
| --- | --- | --- |
| Estructura de Computadores | Media ponderada con un subgrupo de suma | `scaleMax` de un grupo `.sum` |
| Estadística | Fórmula, peso del examen variable | `Formula` + `Expression` |
| Matemática Discreta | Fórmula con tope condicional | condicional en `Expression` |
| Sistemas Operativos | Media + mínimo del 40 % en el examen | mínimos que suspenden (`meetsMinimums`) |
| Álgebra | Media ponderada | nada (encaja) |
| Administración y Gestión de Organizaciones | Media ponderada de 4 partes | nada (encaja) |
| Informática Básica | Media en puntos + tope de 4,9 bajo el mínimo | `capAt` conectado al motor |
| Diseño Software | Media + tope de 4,5 bajo el mínimo de cualquier parte | (`capAt`, igual) |
| Paradigmas de Programación | Fórmula, igual que Estadística | nada (encaja) |

El brief pide seguir añadiendo guías hasta que 10 seguidas no obliguen a cambiar el modelo. De esta
segunda tanda de 5, tres encajaron sin cambios y dos pidieron conectar `capAt`, que el modelo ya
tenía pero el motor no aplicaba. El contador vuelve a empezar desde Paradigmas de Programación.

Dudas abiertas de esta tanda (detalle en cada JSON): Álgebra tiene dos descripciones cortadas con
"[...]" en la propia guía, que podrían esconder una regla. En Diseño Software, la tabla dice "no hace
media" pero el texto concreta un tope de 4,5 (se modela el tope), y las notas se guardan para la
segunda oportunidad solo si son ≥ 4, un matiz que el modelo de recuperación no tiene.

## Icono de la app

`App/Sources/Assets.xcassets/AppIcon.appiconset/icon_1024x1024.png`: un check minimalista (trazo
negro redondeado sobre blanco), generado con PIL en vez de con Xcode/un diseñador — mismo estilo
plano de un solo color que el icono de tpapp. Un único tamaño universal (como ya tenía configurado
`Contents.json`), sin variantes para modo oscuro/tintado. Visto en la pantalla de inicio del
simulador, se lee bien incluso en miniatura.

## Otras decisiones

- **Estructura del repo**: `Package.swift` en la raíz (no en `Engine/` como sugería el brief
  original) con destino `Sources/Engine` + `Tests/EngineTests`, y `App/` con un proyecto generado
  por XcodeGen (`project.yml`, gitignored el `.xcodeproj`). Es el mismo patrón que tpapp, visto
  como referencia a petición de Miguel.
- **App de Mac nativa** (`Grade-macOS`): compila las mismas pantallas que `Grade-iOS`, con el mismo bundle id y contenedor de iCloud. `App/Mac/` tiene lo exclusivo del Mac (menús, icono, permisos y `MacSupport.swift`, que da en macOS los modificadores de iOS y hace de `List` un `Form` agrupado). Sin tour guiado ni enlace con el reloj: el tour está escrito para los gestos y las pantallas del iPhone.
- **`Alternatives.Branch.condition`** es un `String?` libre (p. ej. `"Controles >= 4"`), no una
  expresión estructurada. El brief tampoco lo especifica todavía; no hacía falta más para que las
  guías de referencia encajaran.

## Qué falta (no es para ahora)

- **SwiftData** en lugar del JSON de `Library` (brief §6), cuando haya asignaturas creadas por
  usuarios.
- **Editar fórmulas** (añadir/mover/borrar asignaturas ya existe; cursos se crean solos por año).
- **`Alternatives.Branch.condition`** sigue siendo un `String` libre, sin evaluar — mismo tipo de
  hueco que tenía `Formula` antes de esta vuelta. Aún no hizo falta resolverlo porque ninguna de
  las guías de referencia fuerza una condición real (eligen rama por sesión, no por nota).
- **`Requirement`** no está wireado a ningún booleano de entrada — no hay forma de marcar "esto se
  cumple" ni de que bloquee el aprobado. Ninguna de las guías de referencia lo necesita todavía.
- **Simulador de "fija algunas, resuelve el resto"**: `neededFraction` asume la misma nota en
  todos los componentes pendientes (tal como pide esta primera versión del brief); fijar unos y
  resolver solo otros es trabajo futuro explícito.
- Casos dudosos ya anotados en cada JSON de `guide/extracted/` (régimen de matrícula a tiempo
  parcial en Estadística, componente opcional de prácticas en la oportunidad adelantada de
  Estructura de Computadores) — ninguno de los dos está modelado.

## Año, cuatrimestre y pantalla principal (oct 2026)

- `Course` guarda `year` (el nombre «N.º año» se deriva). `SubjectRecord.term` es el cuatrimestre
  **absoluto** de la carrera (año 2 → cuatrimestres 3 y 4) y es opcional (`nil` = anual). Solo la UI
  lo muestra relativo al año («2.º año · 1.er cuatrimestre»): ver `Period.swift`.
- `Library.Snapshot.version` = 2; las bibliotecas anteriores reciben el cuatrimestre de las
  asignaturas de ejemplo (campo `period` de cada guía) una sola vez.
- Pestañas: Calendario / Asignaturas / Cuenta (Expediente y ajustes dentro de Cuenta).
- Inicio: título grande con año + cuatrimestre, tarjetas con solo icono y nombre, menú de vista
  arriba a la izquierda (solo «Tarjetas»), menú de periodo y «+» arriba a la derecha. Las anuales
  salen bajo «Todo el año». Icono y color de la tarjeta se derivan del nombre/id, no se guardan.

### Carrera personalizable y tarjetas (oct 2026)

- `DegreeSettings` (en `Library`, guardado en el snapshot): años de carrera, periodos por año y
  nombre del periodo («Cuatrimestre», «Semestre»…). Se edita en Cuenta → Tu carrera. Cambiar los
  periodos por año reubica cada asignatura en su mismo año y posición, recortada al nuevo máximo.
- `SubjectRecord.symbol` / `colorName` (opcionales): icono y color elegidos en «Personalizar»; si
  faltan, `SubjectStyle` los deriva del nombre/id.
- Menú de la tarjeta: Personalizar, Mover, Editar evaluación, Eliminar.

## Plantillas de carrera (oct 2026, quitadas en nov 2026)

Hubo un `DegreeTemplate` (lista de asignaturas con su año y cuatrimestre) con el Grado en Ingeniería Informática de la UDC, en Cuenta → Plantillas y como paso de la bienvenida. Se quitó antes de publicar: solo servía a una carrera de una universidad. Las asignaturas de referencia siguen en `Subject.all`, para los tests del motor.

La app arranca vacía y las asignaturas se añaden a mano o desde una copia `.grade`.

Siete guías nuevas modeladas (cada una con su JSON citado en `guide/extracted/` y tests a mano en `InformaticaSyllabiTests`): Cálculo (fórmula tipo Estadística con un `ifGreaterOrEqual` para el mínimo del examen), Programación I, Matemática Discreta del Grado en Informática (`matematicaDiscretaGEI`, distinta de la GCED, cuya guía está cortada con «[…]»), Fundamentos de los Computadores (mínimo del 25 % de cada parte con tope 4,9), Programación II (110 %: la solución de problemas es un punto extra solo con la asignatura aprobada), Tecnología Electrónica (suma de puntos, mitad si el examen < 1,5) y Algoritmos (la prueba objetiva agrupa teoría 55 % y prácticas 20 %).

Límites conocidos: sigue sin haber árbol propio para la extraordinaria. Programación I (examen único al 100 %) y Fundamentos (examen al 70 %, sin controles) la aproximan marcando partes como recuperables. El PDF `q3/estruturaComputadores.pdf` era el del *Máster* (código 100571), no el del Grado: se mantiene el modelo del Grado (202314), que tiene los mismos pesos.

## Examen final, colores, editar partes y copia de seguridad (oct 2026)

- `Grade.isFinalExam` marca el examen final (todas las plantillas lo llevan; las asignaturas guardadas antes lo reciben una vez por nombre en `Library.flagFinalExams`). Una parte cuyas notas son todas examen final sale en su propia tarjeta (`ExamCard`) con un hueco Ordinaria y otro Extraordinaria, cada uno con su nota, su barra y su fecha; tocar un hueco abre solo esa nota en esa convocatoria. Ya no hay selector de convocatoria: el resto de partes usa `activeSession`.
- Barras: azules mientras falte alguna nota de la sección; completa, color por nota: <5 rojo, <7 amarillo, <9 verde, ≥9 morado (`GradeBand`). La longitud es la nota de la parte sobre su máximo.
- Editor: en cada parte, «Cuántas notas» (`Node.resizeNotes`) la convierte en place entre una nota y N notas iguales; el mínimo de la nota pasa al grupo. «Es el examen final» en los ajustes de cada nota.
- Copia de seguridad: `.grade` (`com.migueltaibo.grade.backup`, JSON) con todos los cursos, asignaturas, notas, fechas y ajustes de carrera (`Backup.swift`, `GradeBackup`, versión 1). Cuenta → Copia de seguridad: exportar (hoja de compartir) e importar; abrir un `.grade` desde Archivos/AirDrop pasa por la misma confirmación. Importar sustituye todo.

## Guía docente en el móvil (oct 2026)

Menú `…` de cada asignatura: sin guía solo «Subir guía» (selector de PDF, se valida con `PDFDocument`); con guía, «Abrir guía» (visor `PDFView` en una hoja, con compartir) y «Borrar guía». Los PDF viven en `Application Support/Guides/<id de la asignatura>.pdf` (`Library.setGuide/removeGuide/guideURL`, `guideIDs` observable) y se borran con la asignatura. Van dentro del `.grade` (`GradeBackup.guides`, id → datos en base64, opcional: las copias antiguas siguen abriéndose); importar sustituye también las guías.

## Simulador (oct 2026)

Menú `…` → «Simulador»: abre a pantalla completa la misma pantalla de asignatura sobre una `Library(simulating:)` desechable (una copia en memoria de la asignatura con sus notas actuales, sin archivo: `save()` no hace nada). Todo lo que se escribe vive solo ahí y se pierde al salir con la ✕ (arriba a la izquierda, sustituye al `<`). Dentro se oculta el menú `…` (nada de editar, guías ni fechas) y sale una etiqueta «Simulador · no se guarda nada». Se detecta con `EnvironmentValues.isSimulating`.

## Editor de fórmulas (oct 2026)

`Sources/Engine/FormulaText.swift`: `Expression.parse(_:variables:)` lee una fórmula escrita a mano (`+ - * /`, paréntesis, `min(a; b)`, `max(a; b)`, `si(a >= b; entonces; si no)` también con `<=`; decimales con coma o punto; argumentos separados por `;`) con errores legibles, y `Expression.source` la imprime de vuelta (las 6 fórmulas de referencia hacen ida y vuelta, `FormulaTextTests`). `renamingVariable` renombra una letra en toda la fórmula. `Formula.maxShare(of:)` calcula lo máximo que puede aportar una variable a la nota (en puntos sobre 10).

En el editor, una asignatura con fórmula tiene: un campo de texto de la fórmula con botones para insertar variables y operadores (se aplica en cuanto se lee; si no, queda la última buena y sale el motivo), una vista previa (todo al máximo / todo a 0) y la lista de variables (letra, nombre, cuántas notas, cómo se pone cada una; añadir; borrar solo si la fórmula no la usa). Al revés, el grupo raíz (media ponderada o suma) tiene «Convertir en fórmula»: cada parte pasa a una variable (inicial del nombre) y los pesos a coeficientes. En la pantalla de asignatura las partes de una fórmula muestran «hasta N %».

Repaso de la interfaz (nov 2026): los signos y las letras de las variables van en una barra encima del teclado (teclado de números y signos) y se insertan donde está el cursor; la fórmula se imprime con ×, − y ≥ (`source`), y el parser sigue leyendo `*`, `-` y `>=`. El error sale cuando se deja de escribir, y una letra que aún no es variable ofrece «Añadir X» (`Expression.names(in:)`). «Cómo se escribe» trae ejemplos, y «Probar» calcula la nota final con notas de ejemplo por variable (cada nota de la variable a la misma fracción de su máximo, con sus mínimos), sin guardar nada. Al editar, la lista se desplaza para dejar el campo encima de la barra (`revealFormulaField`).

## Evaluación «Por definir» (oct 2026)

Para asignaturas cuya evaluación aún no se conoce: se apuntan notas por secciones y ya se verá. Es una quinta opción en «Evaluación» de la raíz (Media ponderada / Fórmula / Suma / Nota única / Por definir) y vive en el árbol, no en el `SubjectRecord`: `Group.Combination.undecided`. Así viaja en copias de seguridad y plantillas sin campos nuevos, y cambiar de evaluación es solo cambiar la combinación — secciones, notas y pesos se quedan donde están (las secciones añadidas mientras tanto entran con peso 0; si al pasar a media o suma ninguna tiene peso, se reparten a partes iguales).

- **Motor:** `.undecided` promedia las partes a partes iguales solo para que `evaluate` siga siendo total; la app nunca enseña ese número. `SubjectProgress.isComplete` es siempre falso, así que no entra en la media del expediente, ni en «Aprobadas», ni tiene nota final en la tarjeta de inicio (sí el anillo de notas puestas). Ordenada por nota va por debajo de todas.
- **Editor:** con `\.isUndecidedEvaluation` (entorno del editor) se ocultan en todo el árbol el peso, la evaluación de las secciones, las notas mínimas y los ✓/✗ de reparto. Lo demás igual: nombre, tipo, subsecciones, escala, fecha.
- **Asignatura:** en vez de la tarjeta de nota, una fila «Evaluación por definir · x de n» (la evaluación se elige desde «Editar»). Las tarjetas de sección no llevan peso y su barra cuenta notas puestas, no nota. Sin simulador. La tarjeta de examen solo aparece si alguna nota es el examen final.

## Expediente: tarjetas por periodo y resumen de asignatura (oct 2026)

Cada periodo es su propia tarjeta (cabecera «1º Cuatrimestre · media»), y el año con su media encabeza la primera. Las filas no usan `LabeledContent` (un nombre largo bajaba la nota a otra línea) y la nota va en el color de su franja (`GradeBand`, morado desde 9) en vez del de aprobado/suspenso. Arriba a la derecha, un menú para ordenar las asignaturas de cada periodo (Nombre / Nota, como en inicio pero sin orden personalizado, guardado aparte en `recordSort`). Tocar una asignatura abre `RecordSubjectView`: nota final, notas puestas y cada sección con su peso y su nota sobre 10 cuando tiene todas (si no, «x de n»), con las notas de las secciones de varias debajo. En «Por definir» no se calcula ninguna nota de sección.

## Estabilidad antes de la App Store (oct 2026)

- **El modelo de la app, aparte:** los ficheros sin interfaz (`Library`, `Period`, `NodeEditing`, `CustomSelectionModel`, `BackupModel`, `RecordSummary`) viven en `App/Sources/Model/`. La app los compila como siempre y el paquete Swift también, como el target `AppModel`, para que `swift test` pruebe en el Mac guardar y cargar, copias, estudios archivados y guías sin simulador (`Tests/AppModelTests`).
- **Nunca se guarda encima de un fichero que no se ha podido leer:** iOS puede abrir la app antes del primer desbloqueo tras reiniciar, con `library.json` aún cifrado. Si el fichero existe pero no se lee, `Library` no guarda nada hasta que `reloadIfNeeded()` (al volver la app a primer plano) lo consigue leer. Uno que se lee pero no se entiende se aparta como antes (`library-unreadable-…`); si ni eso se puede, tampoco se toca.
- **Fórmulas de 60 operaciones como mucho:** cada operación anida un nivel más al guardar y cargar, y unos cientos desbordan la pila (la app se cerraría al abrir). Las guías usan unas diez. La copia de seguridad se codifica en un hilo con pila de 16 MB en vez de en una `Task`.
- **Guías compartidas:** una asignatura puede estar a la vez en el estudio actual y en uno archivado (al importar una copia tras archivar); su guía se queda mientras alguno la tenga. Restaurar una copia sin guías conserva las de las asignaturas que siguen.
- **Renombrar notas:** cada `Grade` tiene un `id` opcional (nulo en ficheros antiguos y plantillas). Al abrir el editor, `identifyGrades()` da uno a cada nota sin él o con uno repetido, y se apunta qué id tenía cada nombre; al guardar, `SubjectRecord.reassignGrades(openingIDs:)` lleva cada calificación a la nota con ese id, se llame como se llame ahora. Así da igual renombrar, intercambiar dos nombres pasando por un duplicado, mover una nota a otra sección o borrar una y dar su nombre a otra. Una sección copiada (dividir en varias notas, nota por periodo) repite los ids y la primera copia se queda con ellos y con sus notas. Las calificaciones se siguen guardando por nombre.
- **Pruebas:** `CombinationTests` genera cientos de asignaturas con semilla fija (medias, sumas, fórmulas, nota única, por definir, por periodo, secciones anidadas, letras, escalas raras y cada mínimo con cada consecuencia) y comprueba que la nota es finita y está en rango, que lo peor no supera lo mejor, que la nota necesaria y el plan de aprobado llegan de verdad, y la ida y vuelta por JSON. `LibraryTests` incluye 1.600 operaciones al azar (4 semillas) tras las que lo guardado en disco coincide siempre con lo que hay en memoria.

## Todas las variables de una guía (oct 2026)

- **Evaluación continua o examen único** (ya no se ofrece en el menú desde nov 2026: es rara y el nombre no se entendía; una asignatura que la tenga, de una copia, la sigue viendo y editando): una quinta evaluación de la raíz, «Continua o examen único», que convierte el árbol en `Alternatives`: «Evaluación continua» (lo que había) y «Examen único» (el examen final solo, la misma nota). Una nota con el mismo nombre en dos modalidades es la misma nota. O el estudiante elige (`selected`, también desde «…» en la asignatura) o cuenta la mejor (`pickBest`): la nota que se muestra es la mayor, y se aprueba si alguna modalidad aprueba por sí sola cumpliendo sus mínimos (`Node.passes`). La nota necesaria y el plan siguen la modalidad que menos pide. El aprobado de la raíz va en `Alternatives.minimum`.
- **Extraordinaria propia:** `SubjectRecord.extraordinaryRoot` (editor → «Extraordinaria» → «Se evalúa distinto», empieza como copia). `root(for: .extraordinary)` la usa si existe; las notas con el mismo nombre pasan de la ordinaria según su regla. El editor sigue las notas de cada árbol por id por separado.
- **Qué pasa a la extraordinaria:** cada sección o nota tiene «En la extraordinaria» (`recovery` en `Grade`, `Group` y `Formula`): como siempre (todo menos el examen final), se guarda, se repite, se guarda si llegas a X (`Recovery.savedIfAtLeast`) o no se puede recuperar (se queda la de la ordinaria, bloqueada). Manda la regla más cercana a la nota (`Node.recoveryRule(for:)`). «Para el curso que viene» existe en el modelo pero no en la app: no hay paso de curso.
- **No presentado y matrícula de honor:** por convocatoria y por asignatura, desde «…». NP no es nota ni suspenso y no entra en la media; MH se muestra junto a la nota (la media usa la nota numérica).
- **Redondeo de la nota final:** por asignatura desde nov 2026 (`SubjectRecord.rounding`, en el editor), porque cada guía dice el suyo: sin redondear (por defecto), a la unidad (4,5 → 5), a una décima redondeando o truncando. Solo se aplica a la nota final, con todas las notas puestas; antes, lo asegurado se ve tal cual. El aprobado sí lo tiene en cuenta desde el principio (`status(_:threshold:)` con 4,5 o 4,95); el mínimo propio de la raíz ya no se comprueba aparte porque el objetivo lo sustituye. El redondeo que tuviera el estudio (`DegreeSettings.legacyRounding`, clave `rounding`) pasa a sus asignaturas al cargar. `.unit` se guarda como `wholeNumber`: versiones de desarrollo guardaron `unit` en todas las asignaturas cuando fue el valor por defecto, y así se leen como sin redondear.
- **Bienvenida:** en una instalación nueva, `OnboardingView`: «Bienvenido a Grade» y qué hace, y «¿Cómo empezamos?»: configurar mi curso (las preguntas), importar una copia `.grade` (se restaura y se entra) o por defecto (un grado de 4 años en cuatrimestres), o recuperar de iCloud (lee iCloud en el momento y entra si llega un estudio; si no, dice por qué: sin cuenta, sin conexión o nada guardado). Termina en «Todo listo». Se decide antes del primer fotograma y ocupa la ventana en lugar de la app (no es una hoja que suba sobre el inicio); al acabar, la app aparece con un fundido. Tras importar o recuperar, el inicio abre en el último cuatrimestre del último año (el que se usa cuando no hay vista elegida).

## Consejos en vez de tutorial (nov 2026)

El recorrido guiado (`Tutorial.swift`: 19 pasos sobre un estudio de prueba, con la pantalla oscurecida) se sentía forzado y se quitó, con Cuenta → Tutoriales. En su lugar, consejos de TipKit (`Tips.swift`), como en las apps de Apple: cada uno sale la primera vez que se llega a su sitio y se va con su ✗ o al hacer lo que dice. Inicio (la primera asignatura, cambiar de periodo y, tras abrir 3 asignaturas, reordenar) y la asignatura (poner notas, «…» para editar la evaluación) los muestran de uno en uno (`TipGroup`); el editor, Cuenta y el filtro del calendario tienen el suyo. Los de una pestaña solo salen con esa pestaña en pantalla (las otras siguen vivas detrás).

- **Volver a verlos:** TipKit no deja borrar lo que recuerda con la app abierta, así que el id de cada consejo lleva un número de generación (`GradeTips.generation`) que «Volver a ver los consejos» sube; solo se reconstruye Asignaturas (las demás pantallas crean sus consejos al dibujarse), para que Cuenta no salte arriba. «Borrar todos los datos» también lo sube.
- **Primero, «Consejos»:** una tarjeta que avisa de que irán saliendo y tiene «No mostrar consejos»; los demás esperan a que se cierre. La tarjeta y «Ordénalas a tu manera» (que hablan de la pantalla entera, no de algo concreto) flotan de cristal sobre la barra de pestañas, sin mover nada; el resto son globos. Los de una pantalla con varios llevan «N de M» detrás del título (TipKit no deja nada junto a la ✗). Los globos se quedan en unas tres líneas: si no caben, TipKit los mete en un scroll que enseña la barra al aparecer.
- **Desactivarlos:** «Mostrar consejos» en Cuenta, y «No mostrar consejos» en la tarjeta del principio. Es un `@Parameter` que todas las reglas piden, guardado también en `UserDefaults` para el interruptor.

## Antes de publicar (nov 2026)

Repaso de estabilidad: 8 000 árboles aleatorios por el motor y las operaciones del editor sin un fallo ni un cálculo lento (máx. 0,12 s). Con datos imposibles (escalas o pesos NaN o infinitos, solo posibles a mano) salían números no finitos: `normalize()` pasa ahora `sanitize()` a cada asignatura al cargar, restaurar o recibir de iCloud, y `sanitize()` cubre también las bonificaciones.

## iCloud y Apple Watch (nov 2026)

- **Sigue siendo un JSON por dispositivo:** no se ha pasado a SwiftData. `library.json` es la verdad de cada dispositivo y `CloudSync` lo compara con lo que hay en iCloud (`SyncLedger`, una versión por registro) en vez de que cada edición avise de qué tocó. Con un solo sitio que guarda no hacía falta tocar ninguna mutación.
- **CloudKit, base de datos privada, `CKSyncEngine`:** un registro por asignatura, estudio archivado y guía, y uno («study») con los ajustes, las vistas y el orden. Tipo `GradeItem`, con `modifiedAt` y `payload` (siempre un asset). Así un cambio solo envía esa pieza y dos dispositivos solo chocan si tocan la misma. El orden va en «study» para que reordenar no reenvíe todas.
- **Cuándo sube (`SyncSchedule`):** 2 segundos después del último cambio, y como mucho 15 después del primero si no paran; los cambios de otros dispositivos llegan por push y, con la app en pantalla, se consultan además cada 15 segundos. Antes esperaba 10 minutos, pero entre el Mac y el iPhone se notaba demasiado. Al salir de la app sube lo pendiente en el momento: en iOS con el tiempo de segundo plano y un aviso a `BGTaskScheduler` por si no basta, y en el Mac antes de cerrar (`MacAppDelegate`).
- **Límite de iOS:** una app en segundo plano no tiene temporizadores. Al salir se pide un `BGAppRefreshTask` para esa hora, pero iOS decide cuándo lo ejecuta; si no lo hace, sube al volver a abrir la app. «Sincronizar ahora» está en Cuenta → Datos → iCloud. «Borrar todos los datos» sube en el momento.
- **Conflictos:** gana la edición más reciente de cada pieza, por asignatura entera: dos dispositivos que cambian notas distintas de la misma asignatura antes de sincronizar pierden las del más antiguo. Editar algo que otro dispositivo borró lo recupera. Un dispositivo nuevo, sin asignaturas, acepta lo de iCloud aunque ya haya respondido a las preguntas iniciales, y estas se cierran solas si llega un estudio.
- **Para no borrar nada de iCloud por error:** nada sube hasta haber leído iCloud una vez; con el fichero aún bloqueado no se sincroniza; si `library.json` era ilegible (`lostItsFile`) se olvida lo que se sabía de iCloud y se vuelve a bajar todo en vez de leer el vacío como borrados; un registro que no se entiende (versión más nueva) se ignora sin borrarse. Si el usuario borra los datos desde los ajustes de iCloud, se desactiva la sincronización en vez de volver a subirlos.
- **Reloj:** app `Grade-Watch` (watchOS 26, necesita el iPhone), compila `Sources/Model` y `Sources/Shared`. Pantallas: periodo y asignaturas → asignatura con su nota y sus notas por sección → teclado con la corona para ajustar décimas, o letras. No guarda nada definitivo: el iPhone le manda el estudio actual comprimido por `updateApplicationContext` (`WatchSnapshot`), y cada nota (`WatchChange`) va por `sendMessage` si el iPhone está al alcance, despertándolo, o por `transferUserInfo` si no. La nota se ve al momento porque el reloj la aplica sobre la última copia y la reenvía hasta que una copia confirma su id. En el iPhone entra por `Library.apply`, y de ahí a iCloud como cualquier cambio.
- **Producción:** CloudKit crea el esquema solo en Development. Antes de TestFlight o la App Store hay que pulsar «Deploy Schema Changes» en CloudKit Console, o las versiones de producción no podrán guardar.

## Notas por apuntar (nov 2026)

Junto a «Notas» en la asignatura, «N notas por apuntar»: las notas con fecha ya pasada y sin nota en la convocatoria activa (las que salen tachadas con «—»). Al tocarlo se abre la primera. No cuenta el examen final, que tiene su tarjeta.

## Alertas y widgets (nov 2026)

**Alertas.** Cada fecha de una asignatura (cada convocatoria del examen y cada nota con fecha, `SubjectRecord.alertableDates`) tiene un `DateAlert`: «Por defecto» (lo que diga Cuenta → Alertas para su tipo), «Personalizados» (su propia lista) o «Ninguno». Se guarda en `SubjectRecord.alerts`, por clave (`exam.ordinary`, `exam.extraordinary`, `grade.<id de la nota>`; las notas antiguas sin id usan su nombre), así que viaja con la asignatura por iCloud y en las copias. `mutesAlerts` silencia la asignatura entera. Un aviso (`AlertOffset`) es «a la hora», «N minutos antes» (10 min, 1 h, 1 día, 1 semana… o cualquier cifra) o «N días antes a las HH:MM» (el mismo día a las 8:00, la víspera a las 20:00).

Las preferencias (`AlertPreferences`: activadas, avisos por defecto por tipo, resumen del día, recordatorio de apuntar la nota) son de cada dispositivo, en `UserDefaults`, porque las notificaciones también lo son. Valores iniciales: examen 1 día y 1 hora antes; control 1 día antes; entrega la víspera a las 18:00 y 2 horas antes; otros, nada; recordatorio de nota al día siguiente a las 19:00; resumen del día apagado.

`AlertPlanner` calcula todas las notificaciones desde ahora, ordenadas, y se queda con las 60 primeras (iOS guarda 64 pendientes). Una fecha que ya tiene nota no avisa. `AlertScheduler` las sustituye enteras tras cada cambio de la biblioteca (con medio segundo de margen) y al volver a la app. El permiso se pide al abrir cualquier pantalla de alertas o al poner una fecha, nunca al abrir la app. Tocar una notificación abre su asignatura (`AppRouter`).

En «Fechas», cada fecha tiene una alarma a la derecha (rellena y en color si va a avisar) que abre sus alertas; el «…» de la asignatura tiene «Alertas» con todas.

**Widgets.** Extensión `Grade-Widget` (WidgetKit). No lee la biblioteca: la app deja en el App Group `group.com.migueltaibo.grade` un `WidgetSnapshot` ya calculado (nota de cada asignatura, estado, fechas) tras cada cambio, y pide a los widgets que se redibujen solo si ha cambiado. Así el widget no ejecuta el motor ni depende de la memoria que le deja iOS. Tres widgets: «Calendario» (pequeño: el mes; mediano: el mes y las próximas fechas; grande: el mes y cuatro fechas), «Asignatura» (se elige cuál; pequeño: nota y lo próximo; mediano: nota, barra, cómo vas y sus fechas) y «Próxima fecha» (cuenta atrás en pantalla de inicio y en pantalla bloqueada: circular, rectangular y en línea). Enlaces `grade://calendar` y `grade://subject/<id>`. La línea de tiempo cambia sola cuando pasa cada fecha y a medianoche.

**Notificaciones con la asignatura.** El título de cada aviso es la asignatura; el subtítulo, la fecha («Examen final · Ordinaria») o «¿Ya tienes la nota de…?».

**Calendario.** Cuenta → Alertas → Calendario. `CalendarSync` (EventKit, acceso completo, solo iPhone) mete cada fecha de `Library.calendarEvents` como evento (asignatura · fecha; una hora para exámenes, un instante para entregas, con enlace `grade://subject/<id>`) en un calendario «Grade» que crea en iCloud, o en uno que ya tenga el usuario, incluido uno de Google añadido en Ajustes, que así sale también en Google Calendar y Notion Calendar. Recuerda qué evento es de cada fecha (`UserDefaults`, por dispositivo) y tras cada cambio añade, mueve o borra solo los suyos. Al desactivarlo pregunta si quitar las fechas (con el calendario «Grade» entero si lo creó él). «Exportar archivo .ics» (`ICSWriter`) da una copia puntual para cualquier otra app. Una URL `webcal://` de verdad, a la que suscribirse desde Google sin pasar por el iPhone, necesitaría que las fechas salieran del móvil a un servidor, y la política de privacidad dice que no salen: se ha dejado fuera.

**Calendarios por tipo.** Cada `CalendarGroup` (exámenes, controles, trabajos y entregas, otras fechas, clases) va al calendario principal, a otro (de Grade o del usuario) o a ninguno; elegir el mismo para dos tipos los junta. Los calendarios que crea Grade se apuntan (`ownedIDs`) y se borran solos cuando ningún tipo los usa.

**Fecha de fin.** Las notas (`Grade.endDate`, en el motor, solo presentación) y cada convocatoria del examen (`SubjectRecord.ordinaryExamEndDate` / `extraordinaryExamEndDate`) pueden tener fin, desde «Fechas» («Añadir hora de fin»). Al mover el inicio se mueve el fin con él; al quitar la fecha se quita también. Sin fin, el evento del calendario dura una hora (o es un instante, si es una entrega).

## Horario (nov 2026)

Pestaña «Horario», entre Calendario y Asignaturas. `Library.schedules` guarda uno o varios `ClassSchedule` (nombre, primer y último día, clases semanales, días sin clase y cambios de un solo día). Van en library.json, en el registro `study` de iCloud (opcional, versiones antiguas no lo mandan), en las copias completas y con el estudio al archivarlo. Cada `ScheduledClass` tiene asignatura (o un título propio), tipo («Teoría», «Prácticas»…), día de la semana, horas, aula y un `from`/`until` opcional.

- **Cambiar a mitad.** Al editar una clase que ya ha empezado se elige «Todas las semanas» o «Desde una fecha». Lo segundo (`ClassSchedule.change(_:from:)`) cierra la clase el día antes y crea una copia desde esa fecha, así que las semanas anteriores no cambian. Eliminar funciona igual.
- **Un solo día.** `ClassOverride` por ocurrencia (`<id de la clase>/<aaaa-mm-dd>`): «No hay clase este día» (falta el profesor) o «Cambiar solo este día» (hora, aula, nota).
- **Días sin clase.** `FreePeriod` (festivos, vacaciones): ninguna clase esos días.
- **Calendario.** Las clases que se dan entran en `Library.calendarEvents` como eventos sueltos (grupo «Clases», con aula), no como eventos repetidos, para que las excepciones salgan tal cual.

La pantalla muestra la semana con sus fechas reales (flechas o deslizar), las horas a la izquierda, cada clase como un bloque del color de su asignatura (tachada si no se da, con una marca si se ha cambiado) y una tarjeta «Ahora / Siguiente».

**Horario por asignatura.** El horario se edita sobre todo desde cada asignatura («…» → Horario, o al crearla, opcional): sus clases agrupadas por tipo (Teoría, Prácticas, uno propio…), cada tipo con todas las horas que haga falta. Una hora nueva se puede poner en varios días a la vez (lunes y miércoles de 9 a 11). Por dentro, cada hora sigue siendo un `ScheduledClass` con el tipo en `label`, así que la pestaña Horario, los cambios de un día y el calendario no cambian. Cambiar o quitar una hora que ya se ha dado pregunta «Todas las semanas» o «Desde una fecha». Si aún no hay ningún horario, la primera clase crea uno (desde esta semana, cuatro meses). Las horas que ya terminaron no se listan. Para elegir el tipo se usa un diálogo y no un menú: dentro de la hoja de «Nueva asignatura» el menú no se abría. La hoja de editar una hora cuelga del formulario y no de una sección, porque desde una sección SwiftUI la cerraba nada más abrirse. En la semana, las clases que coinciden se reparten el ancho de la columna.
