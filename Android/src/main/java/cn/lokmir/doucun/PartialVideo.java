package cn.lokmir.doucun;

import java.util.regex.Pattern;

// State belongs to one URL's retry loop only. Never mix different mirrors or representations.
final class PartialVideo {
    private static final Pattern STRONG=Pattern.compile("\"[!#-~]{1,256}\"");
    private String tag;
    private long total;
    void reset(){tag=null;total=0;}
    void begin(String etag,long length,String encoding){
        reset();
        if(length>0&&length<=500L*1024*1024&&etag!=null&&STRONG.matcher(etag).matches()&&identity(encoding)){
            tag=etag;total=length;
        }
    }
    private static boolean identity(String value){return value==null||"identity".equalsIgnoreCase(value);}
    String validator(long offset){return offset>0&&offset<total?tag:null;}
    boolean matches(long offset,String etag,String range,long length,String encoding){
        return validator(offset)!=null&&tag.equals(etag)&&identity(encoding)&&length==total-offset
            &&("bytes "+offset+"-"+(total-1)+"/"+total).equals(range);
    }
}
