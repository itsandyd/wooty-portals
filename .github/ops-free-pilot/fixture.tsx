import React from "react";
import {AbsoluteFill, Composition, registerRoot, useCurrentFrame} from "remotion";

const Fixture: React.FC = () => {
  const frame = useCurrentFrame();
  const markerX = 32 + Math.floor(frame * 1160 / 1799);
  return <AbsoluteFill style={{backgroundColor: "#101827"}}>
    {Array.from({length: 12}, (_, index) => {
      const height = 100 + Math.round(190 * (1 + Math.sin(frame / 64 + index)) / 2);
      return <div key={index} style={{
        position: "absolute", left: 72 + index * 96, bottom: 170,
        width: 64, height, borderRadius: 10,
        backgroundColor: index % 2 ? "#37BDEA" : "#47D6A3",
      }}/>;
    })}
    <div style={{
      position: "absolute", left: markerX, top: 620,
      width: 32, height: 32, backgroundColor: "#FF8832",
    }}/>
  </AbsoluteFill>;
};

registerRoot(() => <Composition id="CloudPilot" component={Fixture}
  durationInFrames={1800} fps={30} width={1280} height={720} />);
