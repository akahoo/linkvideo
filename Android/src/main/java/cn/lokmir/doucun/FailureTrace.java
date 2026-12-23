package cn.lokmir.doucun;

import java.net.URI;
import java.util.*;
import org.json.*;

/** Build diagnostics from counters and typed values, never raw messages or URLs. */
final class FailureTrace {
    private final Deque<String> attempts=new ArrayDeque<>();
    private String page="";
    private int status,hops;
    private String lastHost="";
    private static String host(String raw){
        try{
            URI uri=URI.create(raw);
            String h=uri.getHost();
            if(uri.getRawUserInfo()==null&&h!=null&&h.matches("[a-zA-Z0-9.-]{1,100}"))return h.toLowerCase(Locale.ROOT);
        }catch(RuntimeException ignored){}
        return "未知";
    }
    static String route(String raw){
        String h=host(raw);
        if(!h.equals("aweme.snssdk.com"))return h;
        String query=URI.create(raw).getRawQuery();
        if(query!=null)for(String pair:query.split("&"))if(pair.matches("line=[012]"))return h+" 线路"+pair.charAt(5);
        return h;
    }
    void reset(){page="";attempts.clear();begin();}
    void begin(){status=hops=0;lastHost="";}
    void response(int code,int hop,String raw){status=code;hops=hop;lastHost=host(raw);}
    void failed(int attempt,String entry,Exception failure,long elapsed,long bytes){
        if(attempts.size()==3)attempts.removeFirst();
        attempts.addLast("尝试 "+attempt+"/"+Parser.MAX_ATTEMPTS+" · "+route(entry)+(hops>0?" → "+lastHost+" · "+hops+" 跳":"")
            +" · HTTP "+(status==0?"无响应":status)+" · "+failure.getClass().getSimpleName()
            +" · "+Math.max(0,elapsed)+" ms · "+bytes+" B");
    }
    void page(JSONObject result,int round){
        JSONArray items=result.optJSONArray("candidates");
        int photos=0,videos=0,motion=0;
        if(items!=null)for(int i=0;i<items.length();i++){
            JSONObject item=items.optJSONObject(i);
            if(item==null)continue;
            if("image".equals(item.optString("kind"))){
                photos++;
                if(item.optJSONArray("pairedVideoURLs")!=null&&item.optJSONArray("pairedVideoURLs").length()>0)motion++;
            }else if("video".equals(item.optString("kind")))videos++;
        }
        page="第 "+round+" 次检测 · 图 "+photos+" / 视频 "+videos+" / 配对 "+motion
            +" · 接口"+(result.optBoolean("workResponsePending")?"等待中":result.optBoolean("hasCapturedWorkResponse")?"已返回":"未捕获")
            +" · 结构化图集 "+(result.optBoolean("hasStructuredAlbum")?"是":"否");
    }
    String summary(){
        return (page.isEmpty()?"":"\n"+page)+(attempts.isEmpty()?"":"\n"+String.join("\n",attempts));
    }
}
