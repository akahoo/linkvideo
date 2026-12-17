// Optional live comparison, never fetch a share link, cookie or video.
const {Resolver,lookup}=require('node:dns').promises;
const https=require('node:https');
const hosts=['m.douyin.com','www.douyin.com','v.douyin.com'];
const rounds=5;
function head(host,address){
  return new Promise(resolve=>{
    const req=https.request({host,servername:host,method:'HEAD',agent:false,family:4,
      lookup:(_,opts,cb)=>opts.all?cb(null,[{address,family:4}]):cb(null,address,4)},res=>{
        clearTimeout(timer);res.resume();resolve(res.statusCode);
      });
    const timer=setTimeout(()=>req.destroy(),4000);
    req.on('error',()=>{clearTimeout(timer);resolve(0)});req.end();
  });
}
async function run(server){
  const dns=new Resolver({timeout:1800,tries:1});
  if(server)dns.setServers([server]);
  const times=[],errors={},httpsStatus=[];
  for(let round=0;round<rounds;round++){
    for(const host of hosts){
      const start=performance.now();
      try{
        const address=server?(await dns.resolve4(host))[0]:(await lookup(host,{family:4})).address;
        if(!address)throw Error('empty');
        times.push(Math.round(performance.now()-start));
        if(round===0)httpsStatus.push(await head(host,address));
      }catch(e){errors[e.code||'empty']=(errors[e.code||'empty']||0)+1}
    }
  }
  times.sort((a,b)=>a-b);
  console.log('DNS-test',server||'system',JSON.stringify({ok:times.length,total:rounds*hosts.length,medianMs:times[Math.floor(times.length/2)]??null,maxMs:times.at(-1)??null,errors,httpsStatus}));
}
Promise.all([null,'180.184.1.1','180.184.2.2','223.5.5.5','119.29.29.29'].map(run)).catch(e=>console.error(e.code));

// Test encrypted transports too. Bootstrap AliDNS without relying on OS DNS.
function encrypted(host,server,ip){
  const parts=host.split('.').map(x=>Buffer.concat([Buffer.from([x.length]),Buffer.from(x)]));
  const wire=Buffer.concat([Buffer.from([0,0,1,0,0,1,0,0,0,0,0,0]),...parts,Buffer.from([0,0,1,0,1])]);
  return new Promise((resolve,reject)=>{
    const req=https.request({hostname:ip||server,servername:server,path:'/dns-query',method:'POST',agent:false,
      headers:{Host:server,'Content-Type':'application/dns-message',Accept:'application/dns-message','Content-Length':wire.length}},res=>{
      const chunks=[];
      res.on('data',part=>chunks.push(part));
      res.on('end',()=>{
        clearTimeout(timer);
        const data=Buffer.concat(chunks);
        resolve(res.statusCode===200&&data.length>=12&&data.readUInt16BE(6)>0&&(data[3]&15)===0);
      });
    });
    const timer=setTimeout(()=>req.destroy(),3200);
    req.on('error',e=>{clearTimeout(timer);reject(e)});req.end(wire);
  });
}
for(const [server,ip] of [['dns.alidns.com','223.5.5.5'],['doh.pub',null]]){
  (async()=>{
    const results=[];
    for(const host of hosts)results.push(await encrypted(host,server,ip).catch(e=>e.code||'error'));
    console.log('DoH-test',server,JSON.stringify(results));
  })();
}
