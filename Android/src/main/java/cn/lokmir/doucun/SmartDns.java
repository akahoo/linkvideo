package cn.lokmir.doucun;

import java.io.*;
import java.net.*;
import java.util.*;
import java.util.concurrent.TimeUnit;
import okhttp3.*;
import okhttp3.dnsoverhttps.DnsOverHttps;

/** Only native HTTPS requests enter this path. Keep system routing until name lookup fails. */
final class SmartDns {
    static List<InetAddress> lookup(String host,Dns... providers)throws UnknownHostException{
        for(Dns provider:providers){
            if(Thread.currentThread().isInterrupted())break;
            try{
                List<InetAddress> result=new ArrayList<>();
                for(InetAddress address:provider.lookup(host)){
                    if(address.isAnyLocalAddress()||address.isLinkLocalAddress()||address.isLoopbackAddress()
                            ||address.isSiteLocalAddress()||address.isMulticastAddress())continue;
                    byte[] bytes=address.getAddress();
                    if(bytes.length==16&&(bytes[0]&0xfe)==0xfc)continue;
                    if(bytes.length==4&&((bytes[0]&255)==100&&(bytes[1]&0xc0)==64
                            ||(bytes[0]&255)==198&&(bytes[1]&0xfe)==18))continue;
                    result.add(address);
                }
                if(!result.isEmpty())return result;
            }catch(UnknownHostException ignored){}
        }
        throw new UnknownHostException("DNS 解析失败");
    }

    private static final OkHttpClient base=new OkHttpClient.Builder()
        .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false).build();
    private static Dns encrypted(String domain,String... ips)throws UnknownHostException{
        OkHttpClient client=base.newBuilder().callTimeout(4,TimeUnit.SECONDS).build();
        DnsOverHttps.Builder b=new DnsOverHttps.Builder().client(client)
            .url(HttpUrl.get("https://"+domain+"/dns-query"));
        if(ips.length>0){
            InetAddress[] addresses=new InetAddress[ips.length];
            for(int i=0;i<ips.length;i++)addresses[i]=InetAddress.getByName(ips[i]);
            b.bootstrapDnsHosts(addresses);
        }
        return b.build();
    }

    // The original URL supplies Host, SNI and the certificate name. Do not substitute an IP.
    static HttpURLConnection open(URL url,Store db)throws IOException{
        if(db==null||!db.on("smartDns"))return (HttpURLConnection)url.openConnection();
        if(!url.getProtocol().equals("https"))throw new ProtocolException("只支持 HTTPS");
        return new Connection(url,db);
    }

    private static final class Connection extends HttpURLConnection {
        final Store db;
        volatile Call call;
        volatile boolean cancelled;
        Response response;
        Connection(URL url,Store db){super(url);this.db=db;}
        List<InetAddress> resolve(String host)throws UnknownHostException{
            try{return Dns.SYSTEM.lookup(host);}
            catch(UnknownHostException original){
                // Do not reroute the user's proxy or an unrelated host.
                if(cancelled||!db.on("smartDns")||!url.getHost().equalsIgnoreCase(host))throw original;
                long start=System.nanoTime();
                boolean success=false;
                try{
                    List<InetAddress> found=lookup(host,encrypted("dns.alidns.com","223.5.5.5","223.6.6.6"),encrypted("doh.pub"));
                    success=true;
                    return found;
                }finally{
                    if(db.on("logs"))db.p.edit().putString("dnsResult","系统解析失败，备用解析"+(success?"成功":"失败")
                        +" · "+TimeUnit.NANOSECONDS.toMillis(System.nanoTime()-start)+" ms").apply();
                }
            }
        }
        public void connect()throws IOException{
            if(connected)return;
            Request.Builder req=new Request.Builder().url(url);
            for(Map.Entry<String,List<String>> e:getRequestProperties().entrySet())
                for(String value:e.getValue())req.addHeader(e.getKey(),value);
            OkHttpClient client=base.newBuilder().dns(this::resolve)
                .connectTimeout(getConnectTimeout(),TimeUnit.MILLISECONDS)
                .readTimeout(getReadTimeout(),TimeUnit.MILLISECONDS).build();
            call=client.newCall(req.build());
            if(cancelled)throw new InterruptedIOException();
            response=call.execute();
            connected=true;
        }
        public int getResponseCode()throws IOException{connect();return response.code();}
        public String getHeaderField(String key){return response.header(key);}
        public long getContentLengthLong(){return response.body().contentLength();}
        public InputStream getInputStream()throws IOException{connect();return response.body().byteStream();}
        public boolean usingProxy(){return false;}
        public void disconnect(){
            cancelled=true;
            if(call!=null)call.cancel();
            if(response!=null)response.close();
        }
    }
}
