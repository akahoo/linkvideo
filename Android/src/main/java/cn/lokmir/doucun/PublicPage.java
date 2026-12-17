package cn.lokmir.doucun;

import java.io.*;
import java.net.*;
import java.util.regex.*;

final class PublicPage {
    static final String MOBILE="Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";
    static String canonical(String url){
        if(!Parser.allowed(url,false))return null;
        String path=URI.create(url).getPath();
        Matcher m=Pattern.compile("/(note|video|slides)/(\\d{10,})(?:/|$)").matcher(path);
        if(!m.find()||m.group(1).equals("slides"))return null;
        String next="https://www.douyin.com/"+m.group(1)+"/"+m.group(2);
        return next.equals(url)?null:next;
    }
    String url,html="";
    int status;
    final Store db;
    PublicPage(String start){this(start,null);}
    PublicPage(String start,Store store){url=start;db=store;}
    void fetch() throws IOException {
        for(int hop=0;hop<6;hop++){
            if(!Parser.allowed(url,false)||Thread.currentThread().isInterrupted())return;
            URL u=new URL(url);
            HttpURLConnection h=SmartDns.open(u,db);
            try{
                h.setInstanceFollowRedirects(false);h.setConnectTimeout(4000);h.setReadTimeout(5000);
                h.setUseCaches(false);
                h.setRequestProperty("Cache-Control","no-cache");
                h.setRequestProperty("User-Agent",MOBILE);
                h.setRequestProperty("Accept-Language","zh-CN,zh;q=0.9");
                status=h.getResponseCode();
                if(status>=300&&status<400){
                    String to=h.getHeaderField("Location");
                    if(to==null)return;
                    String next=new URL(u,to).toString();
                    if(!Parser.allowed(next,false))return;
                    url=next;continue;
                }
                if(status!=200||Parser.work(url).isEmpty())return;
                try(InputStream in=h.getInputStream();ByteArrayOutputStream out=new ByteArrayOutputStream()){
                    byte[] buf=new byte[16384];int n;
                    while((n=in.read(buf))!=-1){
                        if(Thread.currentThread().isInterrupted()||out.size()+n>3145728)return;
                        out.write(buf,0,n);
                    }
                    html=out.toString("UTF-8");
                }
                return;
            }finally{h.disconnect();}
        }
    }
}
