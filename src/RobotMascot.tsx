import blue from './assets/robots/blue.png';
import white from './assets/robots/white.png';
import black from './assets/robots/black.png';
import './robot.css';

/** Original image cutouts. Theme changes select a different robot, without recoloring. */
export function RobotMascot({connected, paused=false}: {connected:boolean; paused?:boolean}) {
  const state = !connected ? 'off' : paused ? 'paused' : 'connected';
  return <div className={`d-robot hc-robot-sprite ${state}`} role="img"
    aria-label={`Mascote GestHora — ${!connected ? 'sem conexão' : paused ? 'coleta pausada' : 'conectado'}`}>
    <div className="hc-robot-sprite-motion" aria-hidden="true">
      <img className="hc-robot-image hc-robot-blue" src={blue} alt="" width="240" height="248" draggable={false}/>
      <img className="hc-robot-image hc-robot-white" src={white} alt="" width="240" height="248" draggable={false}/>
      <img className="hc-robot-image hc-robot-black" src={black} alt="" width="240" height="248" draggable={false}/>
    </div>
  </div>;
}
