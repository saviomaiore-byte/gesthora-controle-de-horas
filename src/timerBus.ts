/* Aviso entre telas quando um cronômetro começa ou para.
 *
 * O indicador global vive no layout e as telas que iniciam ou param ficam em
 * árvores separadas, então nenhuma enxerga o estado da outra. Sem este aviso o
 * indicador só apareceria na próxima reconsulta periódica, até 30 s depois —
 * tempo em que a pessoa acha que o cronômetro não começou.
 */
const EVENTO='hc:timer-changed';

export function notifyTimerChanged(){
 window.dispatchEvent(new Event(EVENTO));
}

export function onTimerChanged(callback:()=>void){
 window.addEventListener(EVENTO,callback);
 return()=>window.removeEventListener(EVENTO,callback);
}
